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
use ainkrad_protocol::link::{Down, Login, SessionStart, Up};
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
mod slots;
mod turn;

pub(crate) use slots::Shared;
use slots::Shrink;
use slots::{resume, run};
use turn::{Turn, relative};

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
    },
    Cancel,
    Mode(String),
    Config {
        id: String,
        value: String,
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
        });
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
                    images: attachments.unwrap_or_default(),
                }),
            ),
            Down::SessionAnswer {
                session_id,
                ask_id,
                option_id,
            } => self.send(&session_id, Command::Answer { ask_id, option_id }),
            Down::SessionCancel { session_id } => self.send(&session_id, Command::Cancel),
            Down::SessionTell { session_id, text } => {
                self.shared.tell(session_id.as_str(), text);
            }
            Down::SessionLogin {
                session_id,
                login,
                note,
            } => self.send(&session_id, Command::Login { login, note }),
            Down::SessionMode { session_id, mode } => self.send(&session_id, Command::Mode(mode)),
            Down::SessionConfig {
                session_id,
                config_id,
                value,
            } => self.send(
                &session_id,
                Command::Config {
                    id: config_id,
                    value,
                },
            ),
            // Dropping its sender ends the session.
            Down::SessionEnd { session_id } => {
                self.live.remove(&session_id);
                self.shared.outbox.end(&session_id);
                self.shared.forget(session_id.as_str());
            }
            Down::Welcome { ack, .. } => self.shared.outbox.welcome(&ack),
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
        tokio::spawn(run(Arc::clone(&self.shared), start, receiver, Vec::new()));
    }
}

/// How long a Ready session keeps its agent running before it stops it.
const IDLE: std::time::Duration = std::time::Duration::from_secs(10 * 60);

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
    /// Whether the agent takes images in a prompt (`promptCapabilities.image`).
    images: bool,
    /// Open permission requests: ask id → the agent's JSON-RPC id.
    asks: HashMap<String, Value>,
    /// `session/set_config_option` requests whose answer (the new settings) becomes a config update.
    config_requests: HashSet<u64>,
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
    /// The notes tools' token file, removed when the agent goes.
    notes: Option<crate::mcp::TokenFile>,
    /// What the Brain tells the agent, until its next prompt carries it: once per agent session.
    brief: Option<String>,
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
            let (blocks, attachments) = turn.blocks(self.images);
            let checkpoint = self.checkpoint().await;
            self.emit(Update::User {
                text: turn.text.clone(),
                attachments,
                checkpoint,
            });
            if !turn.images.is_empty() && !self.images {
                let note = "This agent can't see images, so it gets the text only.";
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
            // lose it; tell it again per prompt (B5) if rules get forgotten late in a session.
            let brief = self.brief.take();
            if let Some(brief) = &brief {
                blocks.insert(0, json!({ "type": "text", "text": brief }));
            }
            let prompt = json!({ "sessionId": self.meta.acp_id, "prompt": blocks });
            let result = match self.call("session/prompt", prompt).await {
                Ok(result) => result,
                // A usage limit or a rejected login: Core may move the session to another account.
                Err(Stop::Refused { error, login }) => {
                    self.asks.clear();
                    // The agent refused the prompt that carried it: the next one tells it again.
                    self.brief = brief;
                    let error = Some(self.redactor.text(&error).into_owned());
                    let stop_reason = "error".to_owned();
                    self.emit(Update::TurnEnd {
                        stop_reason,
                        usage: None,
                        error,
                        login_id: login,
                    });
                    self.set_state(SessionState::Waiting);
                    continue;
                }
                Err(stop) => return Err(stop),
            };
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
            self.emit(Update::TurnEnd {
                stop_reason,
                usage,
                error: None,
                login_id: None,
            });
            self.branches().await;
            self.set_state(SessionState::Waiting);
        }
    }

    /// Between turns: waits for the next prompt, still taking what the agent sends. Gives its slot
    /// up when another session waits for one, or after `IDLE`: each idle agent held 100+ MB, and a
    /// small machine swapped (2026-12-25 walk). The next prompt resumes it.
    async fn idle(&mut self) -> Result<Turn, Stop> {
        let deadline = tokio::time::Instant::now() + IDLE;
        loop {
            if let Some(login) = self.switch.take() {
                return Err(Stop::Switch(login, VecDeque::new()));
            }
            let shared = Arc::clone(&self.shared);
            let heard = tokio::select! {
                heard = self.hear() => heard,
                () = shared.park.notified() => {
                    if shared.take_request() {
                        return Err(Stop::Parked);
                    }
                    continue;
                }
                () = tokio::time::sleep_until(deadline) => return Err(Stop::Parked),
            };
            match heard {
                Heard::Core(None) => return Err(Stop::Ended),
                Heard::Core(Some(Command::Prompt(turn))) => return Ok(turn),
                Heard::Core(Some(command)) => self.command(command).await,
                Heard::Agent(None) => return Err(Stop::Failed("The agent stopped.".into())),
                Heard::Agent(Some(msg)) => self.take_from_agent(msg).await,
            }
        }
    }

    /// Sends a request and waits for its answer, taking everything else on the way.
    async fn call(&mut self, method: &str, params: Value) -> Result<Value, Stop> {
        let id = self
            .agent
            .request(method, params)
            .await
            .map_err(|e| Stop::Failed(format!("The agent stopped: {e}")))?;
        loop {
            match self.hear().await {
                Heard::Core(None) => return Err(Stop::Ended),
                Heard::Core(Some(Command::Prompt(turn))) => self.queued.push_back(turn),
                Heard::Core(Some(command)) => self.command(command).await,
                Heard::Agent(None) => return Err(Stop::Failed("The agent stopped.".into())),
                Heard::Agent(Some(msg)) if msg.get("method").is_none() && msg["id"] == id => {
                    let Some(error) = msg.get("error") else {
                        return Ok(msg["result"].clone());
                    };
                    let said = error["message"].as_str().unwrap_or("no reason given");
                    // What it says about a limit is often only in the data.
                    let said = match error.get("data") {
                        Some(data) if !data.is_null() => format!("{said} {data}"),
                        _ => said.to_owned(),
                    };
                    let login = (self.written.as_ref())
                        .and_then(crate::logins::Written::id)
                        .map(|id| LoginId::from(id.to_owned()));
                    return Err(match method {
                        "session/prompt" => Stop::Refused { error: said, login },
                        "session/new" | "session/load" => Stop::Refused {
                            error: format!("The agent refused {method}: {said}"),
                            login,
                        },
                        _ => Stop::Failed(format!("The agent refused {method}: {said}")),
                    });
                }
                Heard::Agent(Some(msg)) => self.take_from_agent(msg).await,
            }
        }
    }

    async fn reply(&mut self, id: Value, result: Value) {
        let _ = self
            .agent
            .write(&json!({ "jsonrpc": "2.0", "id": id, "result": result }))
            .await;
    }

    async fn hear(&mut self) -> Heard {
        tokio::select! {
            msg = self.agent.from.recv() => Heard::Agent(msg),
            command = self.commands.recv() => Heard::Core(command),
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
