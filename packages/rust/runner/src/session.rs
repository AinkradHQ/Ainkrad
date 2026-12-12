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

use ainkrad_protocol::api::{Ask, AskOption, SessionState, Update};
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, SessionStart, Up};
use ainkrad_redact::Redactor;
use serde_json::{Value, json};
use tokio::sync::{Notify, Semaphore, mpsc};

use crate::acp::Agent;
use crate::outbox::{Meta, Outbox};
use crate::requests;
use crate::state::Config;
use crate::workspace::Workspace;

mod open;
mod slots;
mod turn;

pub(crate) use slots::Shared;
use slots::{resume, run};
use turn::{Turn, relative};

/// The machine's live sessions.
pub struct Sessions {
    shared: Arc<Shared>,
    live: HashMap<SessionId, mpsc::UnboundedSender<Command>>,
}

/// What Core asks of a running session.
enum Command {
    Prompt(Turn),
    Answer { ask_id: String, option_id: String },
    Cancel,
    Mode(String),
    Config { id: String, value: String },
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
        });
        let mut live = HashMap::new();
        for (id, meta) in restored {
            let (commands, receiver) = mpsc::unbounded_channel();
            live.insert(id.clone(), commands);
            tokio::spawn(resume(Arc::clone(&shared), id, meta, receiver));
        }
        Self { shared, live }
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
            Down::SessionDiff { req, session_id } => {
                tokio::spawn(crate::diff::reply(self.shared(), req, session_id));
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
                patch,
            } => {
                tokio::spawn(requests::revert(self.shared(), req, session_id, patch));
            }
            Down::SessionBranch {
                req,
                session_id,
                name,
                from,
            } => {
                tokio::spawn(requests::name(self.shared(), req, session_id, name, from));
            }
            Down::SessionPush {
                req,
                session_id,
                branch,
                message,
            } => {
                let shared = self.shared();
                tokio::spawn(requests::push(shared, req, session_id, branch, message));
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
        // No limit here: an open session costs nothing until its agent runs, and that waits for a slot.
        let (commands, receiver) = mpsc::unbounded_channel();
        self.live.insert(id, commands);
        tokio::spawn(run(Arc::clone(&self.shared), start, receiver, Vec::new()));
    }
}

/// Why a session stops early.
enum Stop {
    /// Core ended it.
    Ended,
    /// Something went wrong, said for the person.
    Failed(String),
    /// Idle, it gave its slot to a session that needed one.
    Parked,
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
    /// The worktree, ending in `/`: stripped from the paths the agent sends, so people read them from the repo root.
    root: String,
    /// The login as written at start, sent back to Core if the agent refreshed it.
    written: Option<crate::logins::Written>,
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
            let prompt = json!({ "sessionId": self.meta.acp_id, "prompt": blocks });
            let result = self.call("session/prompt", prompt).await?;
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
            self.emit(Update::TurnEnd { stop_reason, usage });
            self.branches().await;
            self.set_state(SessionState::Waiting);
        }
    }

    /// Tells Core the branches the agent made and the one checked out, when they changed.
    async fn branches(&mut self) {
        let shared = Arc::clone(&self.shared);
        let id = self.id.to_string();
        match tokio::task::spawn_blocking(move || shared.workspace.branches(&id)).await {
            Ok(Ok((current, names))) => {
                let id = self.id.as_str();
                if self
                    .shared
                    .said_branches(id, current.clone(), names.clone())
                {
                    self.emit(Update::Branches { current, names });
                }
            }
            Ok(Err(error)) => tracing::warn!(session = %self.id, %error, "no branches"),
            Err(_) => {}
        }
    }

    /// A snapshot of the files before a turn, to rewind to; none when git can't take one.
    async fn checkpoint(&self) -> Option<String> {
        let shared = Arc::clone(&self.shared);
        let id = self.id.to_string();
        match tokio::task::spawn_blocking(move || shared.workspace.checkpoint(&id)).await {
            Ok(Ok(commit)) => Some(commit),
            Ok(Err(error)) => {
                tracing::warn!(session = %self.id, %error, "no checkpoint");
                None
            }
            Err(_) => None,
        }
    }

    /// Between turns: waits for the next prompt, still taking what the agent sends. Gives its slot
    /// up when another session waits for one.
    async fn idle(&mut self) -> Result<Turn, Stop> {
        loop {
            let shared = Arc::clone(&self.shared);
            let heard = tokio::select! {
                heard = self.hear() => heard,
                () = shared.park.notified() => {
                    if shared.take_request() {
                        return Err(Stop::Parked);
                    }
                    continue;
                }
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
                    return match msg.get("error") {
                        Some(error) => Err(Stop::Failed(format!(
                            "The agent refused {method}: {}",
                            error["message"].as_str().unwrap_or("no reason given")
                        ))),
                        None => Ok(msg["result"].clone()),
                    };
                }
                Heard::Agent(Some(msg)) => self.take_from_agent(msg).await,
            }
        }
    }

    /// Answers, cancels and mode changes, at any point of a turn.
    async fn command(&mut self, command: Command) {
        match command {
            Command::Prompt(turn) => self.queued.push_back(turn),
            Command::Answer { ask_id, option_id } => {
                let Some(id) = self.asks.remove(&ask_id) else {
                    tracing::warn!(session = %self.id, "skipped an answer to an ask that isn't open");
                    return;
                };
                let outcome = json!({ "outcome": "selected", "optionId": option_id });
                self.reply(id, json!({ "outcome": outcome })).await;
                self.emit(Update::Answer { ask_id, option_id });
                self.set_state(SessionState::Working);
            }
            Command::Cancel => {
                let params = json!({ "sessionId": self.meta.acp_id });
                let cancel =
                    json!({ "jsonrpc": "2.0", "method": "session/cancel", "params": params });
                let _ = self.agent.write(&cancel).await;
                for (_, id) in std::mem::take(&mut self.asks) {
                    self.reply(id, json!({ "outcome": { "outcome": "cancelled" } }))
                        .await;
                }
            }
            // Its answer is skipped like any answer nobody waits for.
            Command::Mode(mode) => {
                let params = json!({ "sessionId": self.meta.acp_id, "modeId": mode });
                let _ = self.agent.request("session/set_mode", params).await;
            }
            // The agent answers with every setting; `take_from_agent` turns that into a config update.
            Command::Config { id, value } => {
                let params =
                    json!({ "sessionId": self.meta.acp_id, "configId": id, "value": value });
                if let Ok(request) = self
                    .agent
                    .request("session/set_config_option", params)
                    .await
                {
                    self.config_requests.insert(request);
                }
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

    /// A notification or request from the agent.
    async fn take_from_agent(&mut self, msg: Value) {
        let id = msg.get("id").cloned();
        match (msg["method"].as_str(), id) {
            (Some("session/update"), _) if self.loading => {}
            (Some("session/update"), _) => {
                let mut update = msg["params"]["update"].clone();
                self.redactor.json(&mut update);
                relative(&mut update, &self.root);
                self.emit(Update::Acp(update));
            }
            (Some("session/request_permission"), Some(id)) => {
                let ask_id = format!("ask-{}", self.shared.outbox.next_seq(&self.id));
                let mut tool_call = msg["params"]["toolCall"].clone();
                self.redactor.json(&mut tool_call);
                relative(&mut tool_call, &self.root);
                let options = msg["params"]["options"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .map(|option| AskOption {
                        option_id: option["optionId"].as_str().unwrap_or_default().to_owned(),
                        name: option["name"].as_str().unwrap_or_default().to_owned(),
                        kind: option["kind"].as_str().unwrap_or_default().to_owned(),
                    })
                    .collect();
                self.asks.insert(ask_id.clone(), id);
                self.emit(Update::Ask(Ask {
                    ask_id,
                    tool_call,
                    options,
                }));
                // What hello reports: Core keeps the open question only for `asking`.
                self.set_state(SessionState::Asking);
            }
            (Some(method), Some(id)) => {
                let error = json!({ "code": -32601, "message": format!("{method} isn't offered") });
                let _ = self
                    .agent
                    .write(&json!({ "jsonrpc": "2.0", "id": id, "error": error }))
                    .await;
            }
            (None, Some(id))
                if id
                    .as_u64()
                    .is_some_and(|id| self.config_requests.remove(&id)) =>
            {
                let options = &msg["result"]["configOptions"];
                if options.is_array() {
                    let update = json!({ "sessionUpdate": "config_option_update", "configOptions": options });
                    self.emit(Update::Acp(update));
                }
            }
            // Other notifications, and answers nobody waits for (like a late set_mode).
            _ => {}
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
