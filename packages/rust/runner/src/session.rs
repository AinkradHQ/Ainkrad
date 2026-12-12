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

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use ainkrad_protocol::api::{Ask, AskOption, SessionState, Update};
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, Resume, SessionStart, Up};
use ainkrad_redact::Redactor;
use serde_json::{Value, json};
use tokio::sync::{Notify, OwnedSemaphorePermit, Semaphore, mpsc};

use crate::acp::Agent;
use crate::outbox::{Meta, Outbox};
use crate::state::Config;
use crate::workspace::Workspace;

/// The machine's live sessions.
pub struct Sessions {
    shared: Arc<Shared>,
    live: HashMap<SessionId, mpsc::UnboundedSender<Command>>,
}

/// What every session uses.
pub(crate) struct Shared {
    /// The state folder.
    pub(crate) dir: PathBuf,
    pub(crate) workspace: Workspace,
    logs: PathBuf,
    config: Config,
    pub(crate) redactor: Redactor,
    pub(crate) outbox: Arc<Outbox>,
    /// For replies, which skip the outbox: Core waits on them, and a late one is no use.
    pub(crate) up: mpsc::Sender<Up>,
    /// One per agent process that may run at once (`max_sessions`). A session holds one only while
    /// its agent runs: a Ready session waiting for its next prompt gives it up when another needs it.
    slots: Arc<Semaphore>,
    /// Sessions waiting for a slot, each asking one idle session to stop its agent.
    wanted: AtomicUsize,
    /// Wakes idle sessions, the one idle longest first, to check `wanted`.
    park: Notify,
}

impl Shared {
    /// A slot for an agent: a free one, or the one an idle session gives up. With every slot busy
    /// working, it waits until a turn ends.
    async fn slot(&self) -> OwnedSemaphorePermit {
        if let Ok(slot) = Arc::clone(&self.slots).try_acquire_owned() {
            return slot;
        }
        // ponytail: a request a finished session answered first stays counted, so one idle session
        // later stops its agent for nobody; it reloads on its next prompt.
        self.wanted.fetch_add(1, Ordering::SeqCst);
        self.park.notify_one();
        Arc::clone(&self.slots)
            .acquire_owned()
            .await
            .unwrap_or_else(|_| unreachable!("the slots are never closed"))
    }

    /// An idle session takes one request for its slot, if there is one.
    fn take_request(&self) -> bool {
        self.wanted
            .try_update(Ordering::SeqCst, Ordering::SeqCst, |n| n.checked_sub(1))
            .is_ok()
    }
}

/// What Core asks of a running session.
/// One prompt: its text and the images sent with it (`{type: "image", mime_type, data, name}`).
struct Turn {
    text: String,
    images: Vec<Value>,
}

impl Turn {
    /// The ACP prompt blocks (images only when the agent takes them), and the row's attachments:
    /// each image's name and type, never its bytes.
    fn blocks(&self, images: bool) -> (Vec<Value>, Vec<Value>) {
        let mut blocks = vec![json!({ "type": "text", "text": self.text })];
        let mut attachments = Vec::new();
        for image in &self.images {
            if images {
                blocks.push(json!({ "type": "image", "mimeType": image["mime_type"], "data": image["data"] }));
            }
            attachments.push(
                json!({ "type": "image", "name": image["name"], "mime_type": image["mime_type"] }),
            );
        }
        (blocks, attachments)
    }
}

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
            }
            Down::Welcome { ack, .. } => self.shared.outbox.welcome(&ack),
            Down::Ack(ack) => self.shared.outbox.ack(&ack),
            Down::SessionDiff { req, session_id } => {
                tokio::spawn(crate::diff::reply(
                    Arc::clone(&self.shared),
                    req,
                    session_id,
                ));
            }
            Down::SessionRewind {
                req,
                session_id,
                checkpoint,
            } => {
                tokio::spawn(crate::push::rewind(
                    Arc::clone(&self.shared),
                    req,
                    session_id,
                    checkpoint,
                ));
            }
            Down::SessionFiles { req, session_id } => {
                tokio::spawn(crate::push::files(
                    Arc::clone(&self.shared),
                    req,
                    session_id,
                ));
            }
            Down::SessionRevert {
                req,
                session_id,
                patch,
            } => {
                tokio::spawn(crate::push::revert(
                    Arc::clone(&self.shared),
                    req,
                    session_id,
                    patch,
                ));
            }
            Down::SessionBranch {
                req,
                session_id,
                name,
            } => {
                tokio::spawn(crate::push::name(
                    Arc::clone(&self.shared),
                    req,
                    session_id,
                    name,
                ));
            }
            Down::SessionPush {
                req,
                session_id,
                branch,
                message,
            } => {
                tokio::spawn(crate::push::reply(
                    Arc::clone(&self.shared),
                    req,
                    session_id,
                    branch,
                    message,
                ));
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
        // No limit here: an open session costs nothing until its agent runs, and that waits for a slot.
        let (commands, receiver) = mpsc::unbounded_channel();
        self.live.insert(id, commands);
        tokio::spawn(run(Arc::clone(&self.shared), start, receiver, Vec::new()));
    }
}

/// A row, so it reaches Core in order after the session's other rows, through a dropped link.
fn fail(shared: &Shared, session_id: &SessionId, error: String) {
    tracing::warn!(session = %session_id, %error, "session failed");
    let failed = Update::State {
        state: SessionState::Failed,
        error: Some(error),
    };
    shared.outbox.push(session_id, failed);
}

/// A session without a running agent (one a previous run left, or one that gave up its slot):
/// waits for a prompt, then reloads the agent's session; again each time it gives the slot up.
async fn resume(
    shared: Arc<Shared>,
    id: SessionId,
    mut meta: Meta,
    mut commands: mpsc::UnboundedReceiver<Command>,
) {
    loop {
        let mut mode = meta.mode.clone();
        let prompt = loop {
            match commands.recv().await {
                None => return,
                Some(Command::Prompt(turn)) => break turn,
                Some(Command::Mode(chosen)) => mode = Some(chosen),
                Some(_) => {}
            }
        };
        let start = SessionStart {
            session_id: id.clone(),
            agent: meta.agent.clone(),
            repo_url: meta.repo_url.clone(),
            branch: meta.branch.clone(),
            base: meta.base.clone(),
            prompt: prompt.text,
            mode,
            // The resumed agent session keeps the model it was started with.
            model: None,
            env: BTreeMap::new(),
            login: None,
            github: None,
            resume: Some(Resume {
                acp_session_id: meta.acp_id.clone(),
            }),
        };
        match serve(Arc::clone(&shared), start, commands, prompt.images).await {
            Some((parked, still)) => (meta, commands) = (parked, still),
            None => return,
        }
    }
}

async fn run(
    shared: Arc<Shared>,
    start: SessionStart,
    commands: mpsc::UnboundedReceiver<Command>,
    images: Vec<Value>,
) {
    let id = start.session_id.clone();
    if let Some((meta, commands)) = serve(Arc::clone(&shared), start, commands, images).await {
        resume(shared, id, meta, commands).await;
    }
}

/// Runs the agent while the session holds a slot. Returns what resuming needs when it gave the
/// slot up while idle; nothing once it ended or failed.
async fn serve(
    shared: Arc<Shared>,
    start: SessionStart,
    commands: mpsc::UnboundedReceiver<Command>,
    images: Vec<Value>,
) -> Option<(Meta, mpsc::UnboundedReceiver<Command>)> {
    let id = start.session_id.clone();
    let _slot = shared.slot().await;
    let mut session = match Session::open(Arc::clone(&shared), &start, commands).await {
        Ok(session) => session,
        Err(Stop::Failed(error)) => {
            fail(&shared, &id, error);
            return None;
        }
        Err(Stop::Ended | Stop::Parked) => return None,
    };
    let result = session
        .serve(Turn {
            text: start.prompt,
            images,
        })
        .await;
    if let Some(written) = session.written.take() {
        let state = crate::state::State::at(&shared.dir);
        tokio::task::spawn_blocking(move || crate::logins::upload(&state, &written));
    }
    match result {
        Err(Stop::Failed(error)) => {
            fail(&shared, &id, error);
            None
        }
        // Dropping the session stops its agent; the slot goes with `_slot`.
        Err(Stop::Parked) => {
            tracing::info!(session = %id, "gave its agent's slot to another session");
            Some(session.park())
        }
        Ok(()) | Err(Stop::Ended) => None,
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
    /// The last [`Update::Branches`] Core heard, so an unchanged list isn't sent again.
    said_branches: Option<Update>,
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
        crate::github::apply(&shared.dir, start.github.as_ref(), start.resume.is_some())
            .map_err(|e| Stop::Failed(format!("Couldn't write the GitHub login: {e}")))?;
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
                    .prepare(&id, url.as_deref(), branch.as_deref(), &base)
            })
            .await
            .map_err(|e| Stop::Failed(e.to_string()))?
            .map_err(|e| Stop::Failed(e.to_string()))?
        };
        let applied = crate::logins::apply(
            &shared.dir,
            &start.agent,
            &config,
            start.login.as_ref(),
            start.resume.is_some(),
            &shared.redactor,
        )
        .map_err(|e| Stop::Failed(format!("Couldn't write the {} login: {e}", config.name)))?;
        let mut redactor = applied.redactor;
        let mut env = start.env.clone();
        env.extend(applied.env);
        let exe = std::env::current_exe().unwrap_or_default();
        let github = crate::github::env(&shared.dir, &exe);
        if let Some(token) = github.get("GH_TOKEN") {
            redactor.known("github_token", token);
        }
        env.extend(github);
        let log = shared.logs.join(format!("{}.log", start.session_id));
        let agent = Agent::spawn(&config.command, &work, &env, &log)
            .map_err(|e| Stop::Failed(format!("Couldn't start {}: {e}", config.name)))?;
        let meta = Meta {
            agent: start.agent.clone(),
            repo_url: start.repo_url.clone(),
            branch: start.branch.clone(),
            base: start.base.clone(),
            mode: start.mode.clone(),
            acp_id: String::new(),
            state: SessionState::Working,
        };
        let mut session = Self {
            id: start.session_id.clone(),
            shared,
            commands,
            agent,
            meta,
            loading: false,
            queued: VecDeque::new(),
            images: false,
            asks: HashMap::new(),
            config_requests: HashSet::new(),
            redactor,
            root: format!("{}/", work.display()),
            written: applied.written,
            // Core starts out knowing of no branches.
            said_branches: Some(Update::Branches {
                current: None,
                names: Vec::new(),
            }),
        };
        let init = json!({ "protocolVersion": 1, "clientCapabilities": {} });
        let init = session.call("initialize", init).await?;
        let resumable = init["agentCapabilities"]["loadSession"] == true;
        session.images = init["agentCapabilities"]["promptCapabilities"]["image"] == true;
        let mut cwd = json!({ "cwd": work, "mcpServers": [] });
        // ACP's `systemPrompt` (unstable): agents that offer it learn to branch like a developer.
        let takes_prompt =
            !init["agentCapabilities"]["sessionCapabilities"]["systemPrompt"].is_null();
        if takes_prompt && start.repo_url.is_some() && start.branch.is_none() {
            let text = branching(&start.base);
            cwd["systemPrompt"] =
                json!({ "mode": "append", "content": [{ "type": "text", "text": text }] });
        }
        // The modes the agent offers; each agent names its own, so another agent's mode is skipped, not sent.
        let offered: Vec<String>;
        let answer: Value;
        match &start.resume {
            Some(Resume { acp_session_id }) if resumable => {
                let mut params = cwd;
                params["sessionId"] = json!(acp_session_id);
                session.loading = true;
                let loaded = session.call("session/load", params).await?;
                session.loading = false;
                offered = mode_ids(&loaded);
                answer = loaded;
                session.meta.acp_id.clone_from(acp_session_id);
            }
            resume => {
                let new = session.call("session/new", cwd).await?;
                offered = mode_ids(&new);
                session.meta.acp_id = new["sessionId"].as_str().unwrap_or_default().to_owned();
                answer = new.clone();
                if resume.is_some() {
                    let note = "This agent can't reload a session, so it starts a new one: it doesn't remember the earlier turns.";
                    session.emit(Update::Acp(json!({ "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": note } })));
                }
            }
        }
        // A mode is a preference: one the agent doesn't offer or refuses leaves its own, and the session goes on.
        let offers = |mode: &String| offered.is_empty() || offered.contains(mode);
        if let Some(mode) = start
            .mode
            .clone()
            .filter(offers)
            .or(config.ask_mode.filter(offers))
        {
            let params = json!({ "sessionId": session.meta.acp_id, "modeId": mode });
            match session.call("session/set_mode", params).await {
                Err(Stop::Failed(why)) => {
                    tracing::warn!(session = %session.id, %why, "mode not set")
                }
                Err(stop) => return Err(stop),
                Ok(_) => {}
            }
        }
        // The model, like the mode, is a preference: one the agent doesn't offer is skipped.
        let model_option = answer["configOptions"]
            .as_array()
            .and_then(|options| options.iter().find(|o| o["category"] == "model"))
            .and_then(|o| o["id"].as_str());
        let offers_model = |model: &String| {
            crate::agents::Offers::from_session(&answer)
                .models
                .iter()
                .any(|m| &m.id == model)
        };
        if let (Some(config_id), Some(model)) =
            (model_option, start.model.clone().filter(offers_model))
        {
            let params =
                json!({ "sessionId": session.meta.acp_id, "configId": config_id, "value": model });
            match session.call("session/set_config_option", params).await {
                Err(Stop::Failed(why)) => {
                    tracing::warn!(session = %session.id, %why, "model not set")
                }
                Err(stop) => return Err(stop),
                Ok(_) => {}
            }
        }
        session.set_state(SessionState::Working);
        Ok(session)
    }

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
                let update = Update::Branches { current, names };
                if self.said_branches.as_ref() != Some(&update) {
                    self.said_branches = Some(update.clone());
                    self.emit(update);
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

/// How a session without a branch is told to make its own, the way a developer on the repo would.
fn branching(base: &str) -> String {
    let from = if base == "HEAD" {
        "origin/HEAD".to_owned()
    } else {
        format!("origin/{base}")
    };
    format!(
        "You work in a git worktree that starts detached at {from}. Before you change files, \
         create a branch for the change with `git switch -c <name>`, named the way this repo \
         names branches (see AGENTS.md, CONTRIBUTING.md or recent branches). If it has no rule, \
         use <type>/<short-kebab-summary>, where type is feat, fix, docs, refactor, test, perf \
         or chore, like fix/login-redirect. A separate change gets its own branch, started from \
         {from} with `git switch -c <name> {from}`. Commit on the branch when a piece of work \
         is done, with a Conventional Commits message. Never push and never open pull \
         requests: the person does that from Ainkrad."
    )
}

/// The mode ids in a `session/new` or `session/load` answer (`modes.availableModes`); empty when it lists none.
fn mode_ids(answer: &Value) -> Vec<String> {
    answer["modes"]["availableModes"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|mode| mode["id"].as_str().map(str::to_owned))
        .collect()
}

/// Every string in `value` with the worktree `root` taken out, so `/…/work/ses_1/src/a.rs` reads `src/a.rs`.
fn relative(value: &mut Value, root: &str) {
    match value {
        Value::String(s) if s.contains(root) => *s = s.replace(root, ""),
        Value::Array(items) => items.iter_mut().for_each(|item| relative(item, root)),
        Value::Object(map) => map.values_mut().for_each(|field| relative(field, root)),
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_read_from_the_repo_root() {
        let mut update = json!({ "title": "Read /s/work/ses_1/src/a.rs", "locations": [{ "path": "/s/work/ses_1/b.rs" }],
            "content": [{ "type": "diff", "path": "/elsewhere/c.rs" }] });
        relative(&mut update, "/s/work/ses_1/");
        assert_eq!(update["title"], "Read src/a.rs");
        assert_eq!(update["locations"][0]["path"], "b.rs");
        assert_eq!(update["content"][0]["path"], "/elsewhere/c.rs");
    }

    #[test]
    fn images_become_blocks_and_rows_keep_only_their_names() {
        let turn = Turn {
            text: "Look".into(),
            images: vec![
                json!({ "type": "image", "mime_type": "image/png", "data": "iVBO", "name": "shot.png" }),
            ],
        };
        let (blocks, rows) = turn.blocks(true);
        assert_eq!(
            blocks[1],
            json!({ "type": "image", "mimeType": "image/png", "data": "iVBO" })
        );
        assert_eq!(
            rows,
            vec![json!({ "type": "image", "name": "shot.png", "mime_type": "image/png" })]
        );
        assert_eq!(turn.blocks(false).0.len(), 1);
    }
}
