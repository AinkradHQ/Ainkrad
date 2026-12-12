//! Agent slots and the life of a session around them: a session holds a slot while its agent
//! runs, gives it up (parks) when idle and another session needs one, and reloads its agent on
//! its next prompt.

use std::collections::{BTreeMap, HashMap};
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

use ainkrad_protocol::api::{SessionState, Update};
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{BranchesReply, Resume, SessionStart, Up};
use ainkrad_redact::Redactor;
use serde_json::Value;
use tokio::sync::{Notify, OwnedSemaphorePermit, Semaphore, mpsc};

use super::{Command, Session, Stop, Turn};
use crate::outbox::{Meta, Outbox};
use crate::state::Config;
use crate::workspace::Workspace;

/// What every session uses.
pub(crate) struct Shared {
    /// The state folder.
    pub(crate) dir: PathBuf,
    pub(crate) workspace: Workspace,
    pub(super) logs: PathBuf,
    pub(super) config: Config,
    pub(crate) redactor: Redactor,
    pub(crate) outbox: Arc<Outbox>,
    /// For replies, which skip the outbox: Core waits on them, and a late one is no use.
    pub(crate) up: mpsc::Sender<Up>,
    /// One per agent process that may run at once (`max_sessions`). A session holds one only while
    /// its agent runs: a Ready session waiting for its next prompt gives it up when another needs it.
    pub(super) slots: Arc<Semaphore>,
    /// Sessions waiting for a slot, each asking one idle session to stop its agent.
    pub(super) wanted: AtomicUsize,
    /// Wakes idle sessions, the one idle longest first, to check `wanted`.
    pub(super) park: Notify,
    /// The branches Core last heard of per session, from a row or a reply, so an unchanged
    /// list isn't sent again.
    pub(super) said: Mutex<HashMap<String, BranchesReply>>,
}

impl Shared {
    /// A slot for an agent: a free one, or the one an idle session gives up. With every slot busy
    /// working, it waits until a turn ends.
    pub(super) async fn slot(&self) -> OwnedSemaphorePermit {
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
    pub(super) fn take_request(&self) -> bool {
        self.wanted
            .try_update(Ordering::SeqCst, Ordering::SeqCst, |n| n.checked_sub(1))
            .is_ok()
    }

    /// Forgets an ended session's branches.
    pub(crate) fn forget(&self, session: &str) {
        let mut said = self.said.lock().unwrap_or_else(PoisonError::into_inner);
        said.remove(session);
    }

    /// Records the branches Core now knows of for `session`; whether they differ from before.
    pub(crate) fn said_branches(
        &self,
        session: &str,
        current: Option<String>,
        names: Vec<String>,
    ) -> bool {
        let heard = BranchesReply { current, names };
        let mut said = self.said.lock().unwrap_or_else(PoisonError::into_inner);
        // None heard yet: Core starts out knowing of no branches.
        said.insert(session.to_owned(), heard.clone())
            .unwrap_or_default()
            != heard
    }
}

/// A row, so it reaches Core in order after the session's other rows, through a dropped link.
pub(super) fn fail(shared: &Shared, session_id: &SessionId, error: String) {
    tracing::warn!(session = %session_id, %error, "session failed");
    let failed = Update::State {
        state: SessionState::Failed,
        error: Some(error),
    };
    shared.outbox.push(session_id, failed);
}

/// A session without a running agent (one a previous run left, or one that gave up its slot):
/// waits for a prompt, then reloads the agent's session; again each time it gives the slot up.
pub(super) async fn resume(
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

pub(super) async fn run(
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
