//! AI sessions on this machine. [`Sessions`] takes Core's session frames; each session is one
//! tokio task that prepares its worktree, spawns the agent and speaks ACP with it over stdio
//! (newline-delimited JSON-RPC), turning everything into history rows numbered from 1.
//!
//! A turn: echo the prompt as a `user` row, send `session/prompt`, stream every
//! `session/update` (redacted) as an `acp` row, and end with `turn_end` when the prompt returns.
//! The agent stays up for the next prompt; `session.end` kills its process group and keeps the
//! worktree.
//!
//! A permission request becomes an `ask` row and is held until Core's answer, which is recorded as
//! an `answer` row. Cancel answers open asks `cancelled` and sends `session/cancel`; the turn then
//! ends as the agent reports it. A mode change goes to the agent as `session/set_mode`.
//!
//! ponytail: one frame per row, no batching; rows aren't buffered for a dropped link or a restart
//! (E3-7).

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::Path;
use std::sync::atomic::AtomicUsize;
use std::sync::{Arc, Mutex};

use ainkrad_protocol::api::{SessionState, Update};
use ainkrad_protocol::ids::{LoginId, SessionId};
use ainkrad_protocol::link::{Down, GitHub, Login, SessionStart, Up};
use ainkrad_redact::Redactor;
use serde_json::{Value, json};
use tokio::sync::{Notify, Semaphore, mpsc};

use crate::acp::Agent;
use crate::outbox::{Meta, Outbox};
use crate::requests;
use crate::state::Config;
use crate::workspace::Workspace;

mod heard;
mod open;
mod readonly;
mod rest;
mod slots;
mod turn;

pub(crate) use slots::Shared;
use slots::Shrink;
use slots::{resume, run};
use turn::{Takes, Turn, relative};

/// The machine's live sessions.
pub struct Sessions {
    shared: Arc<Shared>,
    live: HashMap<SessionId, mpsc::UnboundedSender<Command>>,
    /// Every permit the slots semaphore was given.
    capacity: usize,
    /// Permits held back to run fewer than `capacity`, while slots are fewer.
    shrink: Arc<Mutex<Shrink>>,
    /// The task taking those permits, until it has them.
    shrinking: Option<tokio::task::JoinHandle<()>>,
}

/// What Core asks of a running session.
enum Command {
    Prompt(Turn),
    Answer {
        ask_id: String,
        option_id: String,
        /// The kind of the person's own rule that answered it.
        rule: Option<String>,
    },
    Cancel,
    /// A new GitHub token was written: hide it in the session's rows and logs.
    GitHub(GitHub),
    Mode(String),
    Config {
        id: String,
        value: String,
        /// Said in the thread once the agent took it.
        note: Option<String>,
    },
    /// Run on another account from the next turn (`None`: only say `note`).
    Login {
        login: Option<Login>,
        note: String,
    },
}

/// The machine is stopping: an agent that dies now dies with it, and its session comes back at
/// the next start, so it keeps its login and isn't failed (a deploy's restart cost a session
/// its login, 2026-12-26).
static STOPPING: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

pub(crate) fn stopping_now() {
    STOPPING.store(true, std::sync::atomic::Ordering::SeqCst);
}

pub(crate) fn stopping() -> bool {
    STOPPING.load(std::sync::atomic::Ordering::SeqCst)
}

impl Sessions {
    /// Sessions keeping their worktrees, rows and logs in the state folder `dir`, sending to
    /// Core through `up`. `token` is masked wherever it shows up. Sessions a previous run left
    /// are picked up again: they wait for a prompt, which reloads the agent's session. Call it
    /// inside the tokio runtime.
    pub fn new(dir: &Path, config: Config, token: &str, up: mpsc::Sender<Up>) -> Self {
        let mut redactor = Redactor::new();
        redactor.known("machine_token", token);
        let (outbox, restored) = Outbox::open(dir, up.clone());
        let kept: Vec<&str> = restored.iter().map(|(id, _)| id.as_str()).collect();
        crate::logins::forget_all_but(dir, &kept);
        crate::github::forget_all_but(dir, &kept);
        let config_slots = config.max_sessions.max(1);
        let shared = Arc::new(Shared {
            dir: dir.to_owned(),
            workspace: Workspace::at(dir),
            logs: dir.join("logs"),
            config,
            redactor,
            outbox,
            up,
            slots: Arc::new(Semaphore::new(config_slots)),
            wanted: AtomicUsize::new(0),
            park: Notify::new(),
            said: Mutex::new(HashMap::new()),
            told: Mutex::new(HashMap::new()),
            asked: Mutex::new(HashMap::new()),
        });
        tokio::spawn(slots::keep_github_fresh(Arc::downgrade(&shared)));
        let mut live = HashMap::new();
        for (id, meta) in restored {
            let (commands, receiver) = mpsc::unbounded_channel();
            live.insert(id.clone(), commands);
            tokio::spawn(resume(
                Arc::clone(&shared),
                id,
                meta,
                receiver,
                None,
                VecDeque::new(),
            ));
        }
        Self {
            shared,
            live,
            capacity: config_slots,
            shrink: Arc::default(),
            shrinking: None,
        }
    }

    /// The rows on their way to Core; `hello` reads where each session stands from it.
    pub fn outbox(&self) -> Arc<Outbox> {
        Arc::clone(&self.shared.outbox)
    }

    /// Takes one frame from Core. Call it inside the tokio runtime.
    pub fn handle(&mut self, frame: Down) {
        self.live.retain(|_, session| !session.is_closed());
        match frame {
            Down::SessionStart(start) => self.start(*start),
            Down::SessionPrompt {
                session_id,
                text,
                attachments,
            } => self.send(
                &session_id,
                Command::Prompt(Turn {
                    text,
                    attachments: attachments.unwrap_or_default(),
                }),
            ),
            Down::SessionAnswer {
                session_id,
                ask_id,
                option_id,
                rule,
            } => self.send(
                &session_id,
                Command::Answer {
                    ask_id,
                    option_id,
                    rule,
                },
            ),
            Down::SessionCancel { session_id } => self.send(&session_id, Command::Cancel),
            Down::SessionTell { session_id, text } => {
                self.shared.tell(session_id.as_str(), text);
            }
            Down::SessionLogin {
                session_id,
                login,
                note,
            } => self.send(&session_id, Command::Login { login, note }),
            // Written here, not by the session's task, which may be parked or waiting for a slot.
            Down::SessionGitHub { session_id, github } => {
                self.shared.answered_github(Some(&session_id));
                if self.live.contains_key(&session_id) {
                    let folder = crate::github::folder(&self.shared.dir, session_id.as_str());
                    if let Err(error) = crate::github::apply(&folder, Some(&github), false) {
                        let session = session_id.as_str();
                        tracing::warn!(%session, %error, "couldn't write the new GitHub token");
                    }
                    self.send(&session_id, Command::GitHub(github));
                }
            }
            Down::SessionMode { session_id, mode } => self.send(&session_id, Command::Mode(mode)),
            Down::SessionConfig {
                session_id,
                config_id,
                value,
                note,
            } => self.send(
                &session_id,
                Command::Config {
                    id: config_id,
                    value,
                    note,
                },
            ),
            // Dropping its sender ends the session.
            Down::SessionEnd { session_id } => {
                self.live.remove(&session_id);
                self.shared.outbox.end(&session_id);
                self.shared.forget(session_id.as_str());
            }
            Down::Welcome { ack, .. } => {
                self.shared.answered_github(None);
                self.shared.outbox.welcome(&ack);
            }
            Down::Ack(ack) => self.shared.outbox.ack(&ack),
            Down::SessionDiff {
                req,
                session_id,
                repo,
            } => {
                tokio::spawn(crate::diff::reply(self.shared(), req, session_id, repo));
            }
            Down::SessionRewind {
                req,
                session_id,
                checkpoint,
            } => {
                tokio::spawn(requests::rewind(self.shared(), req, session_id, checkpoint));
            }
            Down::SessionFiles { req, session_id } => {
                tokio::spawn(requests::files(self.shared(), req, session_id));
            }
            Down::SessionRevert {
                req,
                session_id,
                repo,
                patch,
            } => {
                let shared = self.shared();
                tokio::spawn(requests::revert(shared, req, session_id, repo, patch));
            }
            Down::SessionBranch {
                req,
                session_id,
                repo,
                name,
                from,
            } => {
                let shared = self.shared();
                tokio::spawn(requests::name(shared, req, session_id, repo, name, from));
            }
            Down::SessionPush {
                req,
                session_id,
                repo,
                branch,
                message,
                github,
            } => {
                let shared = self.shared();
                let to = requests::Push {
                    repo,
                    branch,
                    message,
                    github,
                };
                tokio::spawn(requests::push(shared, req, session_id, to));
            }
            _ => {}
        }
    }

    fn shared(&self) -> Arc<Shared> {
        Arc::clone(&self.shared)
    }

    fn send(&self, session_id: &SessionId, command: Command) {
        if let Some(session) = self.live.get(session_id) {
            let _ = session.send(command);
        }
    }

    fn start(&mut self, start: SessionStart) {
        // The id names its folder and log file: never anything but a session id.
        if SessionId::parse(start.session_id.as_str()).is_none() {
            tracing::warn!("skipped a session.start whose id isn't a session id");
            return;
        }
        // Core sends a start again after a reconnect if it saw no rows yet.
        if self.live.contains_key(&start.session_id) {
            return;
        }
        let id = start.session_id.clone();
        // From here it is a running session, so a clean leaves the workspace it is about to get.
        self.shared.outbox.hold(&id);
        // No limit here: an open session costs nothing until its agent runs, and that waits for a slot.
        let (commands, receiver) = mpsc::unbounded_channel();
        self.live.insert(id, commands);
        tokio::spawn(run(Arc::clone(&self.shared), start, receiver));
    }
}

/// Why a session stops early.
enum Stop {
    /// Core ended it.
    Ended,
    /// Something went wrong, said for the person.
    Failed(String),
    /// Idle, it gave its slot to a session that needed one, or stayed idle too long.
    Parked,
    /// It stopped its agent to start it again on another account, with the turns still to run.
    Switch(Login, VecDeque<Turn>),
    /// The agent itself refused a prompt (the turn ends, the session goes on) or to open or load
    /// the session: what it said, and the Core account it ran on.
    Refused {
        error: String,
        login: Option<LoginId>,
    },
}

struct Session {
    id: SessionId,
    shared: Arc<Shared>,
    commands: mpsc::UnboundedReceiver<Command>,
    agent: Agent,
    meta: Meta,
    /// While `session/load` replays the history Core already has: its updates aren't rows.
    loading: bool,
    queued: VecDeque<Turn>,
    /// What the agent takes in a prompt besides text.
    takes: Takes,
    /// Open permission requests: ask id → the agent's JSON-RPC id.
    asks: HashMap<String, Value>,
    /// `session/set_config_option` requests whose answer (the new settings) becomes a config update,
    /// each with the line to say once the agent took it.
    config_requests: HashMap<u64, Option<String>>,
    /// The machine's redactor plus this session's login values.
    redactor: Redactor,
    /// Steps on the agent's own files (its home in the session's login folder), never shown.
    hidden: HashSet<String>,
    /// The session's login folder, ending in `/`: steps whose every path is in it are the agent's own.
    login_folder: String,
    /// The worktree, ending in `/`: stripped from the paths the agent sends, so people read them from the repo root.
    root: String,
    /// The login as written at start, sent back to Core if the agent refreshed it.
    written: Option<crate::logins::Written>,
    /// The account to run on from the next turn.
    switch: Option<Login>,
    /// The agent's words in the turn that runs, while words are all it gave: `None` once it used a
    /// tool, and between turns.
    said: Option<String>,
    /// The notes tools' token file, removed when the agent goes.
    notes: Option<crate::mcp::TokenFile>,
    /// What the Brain tells the agent, until its next prompt carries it: once per agent session.
    brief: Option<String>,
    /// Work the agent left running beyond a turn, by the ids its adapter gives it: a command in
    /// the background, a turn it started itself. While there is any, the session works.
    background: HashSet<String>,
    /// The end of the agent's latest message: what it asks of the person is read from it.
    words: String,
}

/// What a session waits on.
enum Heard {
    Agent(Option<Value>),
    Core(Option<Command>),
}

impl Session {
    /// Runs turns until Core ends the session.
    async fn serve(&mut self, first: Turn) -> Result<(), Stop> {
        let mut next = Some(first);
        loop {
            let turn = match next.take().or_else(|| self.queued.pop_front()) {
                Some(turn) => turn,
                None => self.idle().await?,
            };
            // Switched while a turn ran: the next one runs on the new account.
            if let Some(login) = self.switch.take() {
                let mut pending = std::mem::take(&mut self.queued);
                pending.push_front(turn);
                return Err(Stop::Switch(login, pending));
            }
            self.set_state(SessionState::Working);
            let (blocks, attachments, left_out) = turn.blocks(self.takes);
            let checkpoint = self.checkpoint().await;
            self.emit(Update::User {
                text: turn.text.clone(),
                attachments,
                checkpoint,
            });
            if let Some(note) = left_out {
                self.emit(Update::Acp(json!({ "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": note } })));
            }
            let mut blocks = blocks;
            let told = self.shared.take_told(self.id.as_str());
            if !told.is_empty() {
                let text = format!("(From Ainkrad, not the person: {})", told.join(" "));
                blocks.insert(0, json!({ "type": "text", "text": text }));
            }
            // Before everything else, and after the `user` row went out: the person never said it.
            // ponytail: told once, in the first prompt. An agent that compacts a long session may
            // lose it; Core tells the memories a later prompt needs with that prompt (`take_told`).
            let brief = self.brief.take();
            if let Some(brief) = &brief {
                blocks.insert(0, json!({ "type": "text", "text": brief }));
            }
            let prompt = json!({ "sessionId": self.meta.acp_id, "prompt": blocks });
            self.said = Some(String::new());
            self.words.clear();
            let answered = self.call("session/prompt", prompt).await;
            let result = match answered.and_then(|result| self.refused_in_words(result)) {
                Ok(result) => result,
                // A usage limit or a rejected login: Core may move the session to another account.
                Err(Stop::Refused { error, login }) => {
                    self.asks.clear();
                    // The agent refused the prompt that carried them: the next one tells them again.
                    self.brief = brief;
                    for line in told {
                        self.shared.tell(self.id.as_str(), line);
                    }
                    let error = Some(self.redactor.text(&error).into_owned());
                    let stop_reason = "error".to_owned();
                    self.emit(Update::TurnEnd {
                        stop_reason,
                        usage: None,
                        error,
                        login_id: login,
                        busy: false,
                        needs: None,
                    });
                    self.set_state(SessionState::Waiting);
                    continue;
                }
                Err(stop) => return Err(stop),
            };
            self.meta.told |= brief.is_some();
            let stop_reason = result["stopReason"]
                .as_str()
                .unwrap_or("end_turn")
                .to_owned();
            let usage = result
                .get("usage")
                .filter(|usage| !usage.is_null())
                .cloned();
            // A request the agent left open is dead once its turn is over.
            self.asks.clear();
            self.turn_ended(stop_reason, usage).await;
        }
    }

    fn emit(&self, update: Update) {
        self.shared.outbox.push(&self.id, update);
    }

    /// Stops the agent (on drop) and keeps what resuming needs: its settings and Core's commands.
    fn park(self) -> (Meta, mpsc::UnboundedReceiver<Command>) {
        (self.meta, self.commands)
    }

    fn set_state(&mut self, state: SessionState) {
        self.meta.state = state;
        self.shared.outbox.save(&self.id, &self.meta);
    }
}
