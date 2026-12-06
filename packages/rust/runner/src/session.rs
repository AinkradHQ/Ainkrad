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

use std::collections::{HashMap, VecDeque};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Arc;

use ainkrad_protocol::api::{Ask, AskOption, SessionState, SessionUpdateRow, Update};
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, SessionStart, Up};
use ainkrad_redact::Redactor;
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::process::{Child, ChildStdin};
use tokio::sync::mpsc;

use crate::state::Config;
use crate::workspace::Workspace;

/// The environment an agent keeps from the machine's; everything else comes from the session.
const KEPT_ENV: &[&str] = &["PATH", "HOME", "USER", "LANG", "TERM", "SHELL", "TMPDIR"];

/// The machine's live sessions.
pub struct Sessions {
    shared: Arc<Shared>,
    live: HashMap<SessionId, mpsc::UnboundedSender<Command>>,
}

/// What every session uses.
struct Shared {
    workspace: Workspace,
    logs: PathBuf,
    config: Config,
    redactor: Redactor,
    up: mpsc::Sender<Up>,
}

/// What Core asks of a running session.
enum Command {
    Prompt(String),
    Answer { ask_id: String, option_id: String },
    Cancel,
    Mode(String),
}

impl Sessions {
    /// Sessions keeping their worktrees and logs in the state folder `dir`, sending to Core
    /// through `up`. `token` is masked wherever it shows up.
    pub fn new(dir: &Path, config: Config, token: &str, up: mpsc::Sender<Up>) -> Self {
        let mut redactor = Redactor::new();
        redactor.known("machine_token", token);
        let shared = Shared {
            workspace: Workspace::at(dir),
            logs: dir.join("logs"),
            config,
            redactor,
            up,
        };
        Self {
            shared: Arc::new(shared),
            live: HashMap::new(),
        }
    }

    /// Takes one frame from Core. Call it inside the tokio runtime.
    pub fn handle(&mut self, frame: Down) {
        self.live.retain(|_, session| !session.is_closed());
        match frame {
            Down::SessionStart(start) => self.start(*start),
            Down::SessionPrompt {
                session_id, text, ..
            } => self.send(&session_id, Command::Prompt(text)),
            Down::SessionAnswer {
                session_id,
                ask_id,
                option_id,
            } => self.send(&session_id, Command::Answer { ask_id, option_id }),
            Down::SessionCancel { session_id } => self.send(&session_id, Command::Cancel),
            Down::SessionMode { session_id, mode } => self.send(&session_id, Command::Mode(mode)),
            // Dropping its sender ends the session.
            Down::SessionEnd { session_id } => {
                self.live.remove(&session_id);
            }
            _ => {}
        }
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
        if self.live.len() >= self.shared.config.max_sessions {
            let error = format!(
                "This machine is busy: it already runs {} sessions, its limit (max_sessions in config.toml).",
                self.live.len()
            );
            let up = self.shared.up.clone();
            tokio::spawn(async move { fail(&up, id, error).await });
            return;
        }
        let (commands, receiver) = mpsc::unbounded_channel();
        self.live.insert(id, commands);
        tokio::spawn(run(Arc::clone(&self.shared), start, receiver));
    }
}

async fn fail(up: &mpsc::Sender<Up>, session_id: SessionId, error: String) {
    tracing::warn!(session = %session_id, %error, "session failed");
    let _ = up
        .send(Up::SessionState {
            session_id,
            state: SessionState::Failed,
            error: Some(error),
        })
        .await;
}

async fn run(shared: Arc<Shared>, start: SessionStart, commands: mpsc::UnboundedReceiver<Command>) {
    let id = start.session_id.clone();
    let mut session = match Session::open(Arc::clone(&shared), &start, commands).await {
        Ok(session) => session,
        Err(Stop::Failed(error)) => return fail(&shared.up, id, error).await,
        Err(Stop::Ended) => return,
    };
    // Dropping the session stops its agent.
    let result = session.serve(start.prompt).await;
    if let Err(Stop::Failed(error)) = result {
        fail(&shared.up, id, error).await;
    }
}

/// Why a session stops early.
enum Stop {
    /// Core ended it.
    Ended,
    /// Something went wrong, said for the person.
    Failed(String),
}

struct Session {
    id: SessionId,
    shared: Arc<Shared>,
    commands: mpsc::UnboundedReceiver<Command>,
    agent: Agent,
    acp_id: String,
    seq: u64,
    queued: VecDeque<String>,
    /// Open permission requests: ask id → the agent's JSON-RPC id.
    asks: HashMap<String, Value>,
}

/// What a session waits on.
enum Heard {
    Agent(Option<Value>),
    Core(Option<Command>),
}

impl Session {
    async fn open(
        shared: Arc<Shared>,
        start: &SessionStart,
        commands: mpsc::UnboundedReceiver<Command>,
    ) -> Result<Self, Stop> {
        let Some(config) = shared.config.agents.get(&start.agent).cloned() else {
            return Err(Stop::Failed(format!(
                "This machine has no agent `{}`: add it under [agents] in config.toml.",
                start.agent
            )));
        };
        let work = {
            let shared = Arc::clone(&shared);
            let (id, url, branch, base) = (
                start.session_id.to_string(),
                start.repo_url.clone(),
                start.branch.clone(),
                start.base.clone(),
            );
            tokio::task::spawn_blocking(move || {
                shared
                    .workspace
                    .prepare(&id, url.as_deref(), &branch, &base)
            })
            .await
            .map_err(|e| Stop::Failed(e.to_string()))?
            .map_err(|e| Stop::Failed(e.to_string()))?
        };
        let log = shared.logs.join(format!("{}.log", start.session_id));
        let agent = Agent::spawn(&config.command, &work, &start.env, &log)
            .map_err(|e| Stop::Failed(format!("Couldn't start {}: {e}", config.name)))?;
        let mut session = Self {
            id: start.session_id.clone(),
            shared,
            commands,
            agent,
            acp_id: String::new(),
            seq: 0,
            queued: VecDeque::new(),
            asks: HashMap::new(),
        };
        session
            .call(
                "initialize",
                json!({ "protocolVersion": 1, "clientCapabilities": {} }),
            )
            .await?;
        let new = session
            .call("session/new", json!({ "cwd": work, "mcpServers": [] }))
            .await?;
        session.acp_id = new["sessionId"].as_str().unwrap_or_default().to_owned();
        if let Some(mode) = start.mode.clone().or(config.ask_mode) {
            session
                .call(
                    "session/set_mode",
                    json!({ "sessionId": session.acp_id, "modeId": mode }),
                )
                .await?;
        }
        Ok(session)
    }

    /// Runs turns until Core ends the session.
    async fn serve(&mut self, first: String) -> Result<(), Stop> {
        let mut next = Some(first);
        loop {
            let text = match next.take().or_else(|| self.queued.pop_front()) {
                Some(text) => text,
                None => self.idle().await?,
            };
            self.emit(Update::User {
                text: text.clone(),
                attachments: Vec::new(),
            })
            .await;
            let prompt =
                json!({ "sessionId": self.acp_id, "prompt": [{ "type": "text", "text": text }] });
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
            self.emit(Update::TurnEnd { stop_reason, usage }).await;
        }
    }

    /// Between turns: waits for the next prompt, still taking what the agent sends.
    async fn idle(&mut self) -> Result<String, Stop> {
        loop {
            match self.hear().await {
                Heard::Core(None) => return Err(Stop::Ended),
                Heard::Core(Some(Command::Prompt(text))) => return Ok(text),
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
                Heard::Core(Some(Command::Prompt(text))) => self.queued.push_back(text),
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
            Command::Prompt(text) => self.queued.push_back(text),
            Command::Answer { ask_id, option_id } => {
                let Some(id) = self.asks.remove(&ask_id) else {
                    tracing::warn!(session = %self.id, "skipped an answer to an ask that isn't open");
                    return;
                };
                let outcome = json!({ "outcome": "selected", "optionId": option_id });
                self.reply(id, json!({ "outcome": outcome })).await;
                self.emit(Update::Answer { ask_id, option_id }).await;
            }
            Command::Cancel => {
                let params = json!({ "sessionId": self.acp_id });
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
                let params = json!({ "sessionId": self.acp_id, "modeId": mode });
                let _ = self.agent.request("session/set_mode", params).await;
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
            (Some("session/update"), _) => {
                let mut update = msg["params"]["update"].clone();
                self.shared.redactor.json(&mut update);
                self.emit(Update::Acp(update)).await;
            }
            (Some("session/request_permission"), Some(id)) => {
                let ask_id = format!("ask-{}", self.seq + 1);
                let mut tool_call = msg["params"]["toolCall"].clone();
                self.shared.redactor.json(&mut tool_call);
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
                }))
                .await;
            }
            (Some(method), Some(id)) => {
                let error = json!({ "code": -32601, "message": format!("{method} isn't offered") });
                let _ = self
                    .agent
                    .write(&json!({ "jsonrpc": "2.0", "id": id, "error": error }))
                    .await;
            }
            // Other notifications, and answers nobody waits for (like a late set_mode).
            _ => {}
        }
    }

    async fn emit(&mut self, update: Update) {
        self.seq += 1;
        let row = SessionUpdateRow {
            seq: self.seq,
            at: jiff::Timestamp::now(),
            update,
        };
        let _ = self
            .shared
            .up
            .send(Up::SessionEvents {
                session_id: self.id.clone(),
                events: vec![row],
            })
            .await;
    }
}

/// An agent process speaking ACP over its stdio.
struct Agent {
    child: Child,
    stdin: ChildStdin,
    from: mpsc::Receiver<Value>,
    next_id: u64,
}

impl Agent {
    fn spawn(
        command: &[String],
        cwd: &Path,
        env: &std::collections::BTreeMap<String, String>,
        log: &Path,
    ) -> std::io::Result<Self> {
        let (program, args) = command
            .split_first()
            .ok_or_else(|| std::io::Error::other("its command in config.toml is empty"))?;
        if let Some(folder) = log.parent() {
            std::fs::create_dir_all(folder)?;
        }
        let mut child = tokio::process::Command::new(program)
            .args(args)
            .current_dir(cwd)
            .env_clear()
            .envs(
                KEPT_ENV
                    .iter()
                    .filter_map(|key| std::env::var(key).ok().map(|value| (*key, value))),
            )
            .envs(env)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(std::fs::File::create(log)?)
            .process_group(0)
            .kill_on_drop(true)
            .spawn()?;
        let (stdin, stdout) = (child.stdin.take(), child.stdout.take());
        let (Some(stdin), Some(stdout)) = (stdin, stdout) else {
            return Err(std::io::Error::other("no pipes to it"));
        };
        let (to_session, from) = mpsc::channel(256);
        tokio::spawn(async move {
            let mut lines = BufReader::new(stdout).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                match serde_json::from_str::<Value>(&line) {
                    Ok(msg) => {
                        if to_session.send(msg).await.is_err() {
                            return;
                        }
                    }
                    Err(_) => tracing::debug!("skipped a line from the agent that isn't JSON"),
                }
            }
        });
        Ok(Self {
            child,
            stdin,
            from,
            next_id: 0,
        })
    }

    async fn request(&mut self, method: &str, params: Value) -> std::io::Result<u64> {
        self.next_id += 1;
        let id = self.next_id;
        self.write(&json!({ "jsonrpc": "2.0", "id": id, "method": method, "params": params }))
            .await?;
        Ok(id)
    }

    async fn write(&mut self, msg: &Value) -> std::io::Result<()> {
        let mut line = msg.to_string();
        line.push('\n');
        self.stdin.write_all(line.as_bytes()).await?;
        self.stdin.flush().await
    }
}

/// Stops the agent and whatever it started (`npx` runs the agent as its child), however the
/// session ends, even while it is still opening.
impl Drop for Agent {
    fn drop(&mut self) {
        if let Some(pid) = self.child.id() {
            let _ = std::process::Command::new("kill")
                .args(["-KILL", &format!("-{pid}")])
                .status();
        }
        let _ = self.child.start_kill();
    }
}
