//! Agent slots and the life of a session around them: a session holds a slot while its agent
//! runs, gives it up (parks) when idle and another session needs one, and reloads its agent on
//! its next prompt.

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

use ainkrad_protocol::api::{SessionState, Update};
use ainkrad_protocol::ids::{LoginId, SessionId};
use ainkrad_protocol::link::{BranchesReply, Login, Resume, SessionStart, Up};
use ainkrad_redact::Redactor;
use serde_json::Value;
use tokio::sync::{Notify, OwnedSemaphorePermit, Semaphore, mpsc};

use super::{Command, Session, Stop, Turn};
use crate::outbox::{Meta, Outbox};
use crate::state::Config;
use crate::workspace::Workspace;

/// Permits taken back from the slots, and which resize they are for: a task from an older
/// resize hands its permits back instead of keeping them.
#[derive(Default)]
pub(super) struct Shrink {
    generation: u64,
    held: Option<tokio::sync::OwnedSemaphorePermit>,
}

impl super::Sessions {
    /// Runs `slots` agents at once from now on: more start at once, and fewer as running ones
    /// stop. Call it inside the tokio runtime.
    pub fn resize(&mut self, slots: usize) {
        let slots = slots.max(1);
        // Undo an earlier shrink first: every permit counts again.
        if let Some(task) = self.shrinking.take() {
            task.abort();
        }
        let generation = {
            let mut shrink = self.shrink.lock().unwrap_or_else(PoisonError::into_inner);
            shrink.generation += 1;
            shrink.held = None;
            shrink.generation
        };
        if slots > self.capacity {
            self.shared.slots.add_permits(slots - self.capacity);
            self.capacity = slots;
        } else if let Ok(fewer) = u32::try_from(self.capacity - slots)
            && fewer > 0
        {
            // ponytail: waits for agents to stop on their own; an idle one gives its slot up
            // only when another session asks for one.
            let all = Arc::clone(&self.shared.slots);
            let shrink = Arc::clone(&self.shrink);
            self.shrinking = Some(tokio::spawn(async move {
                if let Ok(taken) = all.acquire_many_owned(fewer).await {
                    let mut shrink = shrink.lock().unwrap_or_else(PoisonError::into_inner);
                    // A later resize undid this one: the permits go back.
                    if shrink.generation == generation {
                        shrink.held = Some(taken);
                    }
                }
            }));
        }
    }
}

/// What a session gave up its agent with.
type Parked = (Meta, mpsc::UnboundedReceiver<Command>);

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
    /// What Ainkrad did in a session's worktree that its agent should hear at its next turn, like
    /// a push: the agent said "no pull request exists yet" after Ainkrad opened two (2026-12-25 walk).
    pub(super) told: Mutex<HashMap<String, Vec<String>>>,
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

    /// Keeps `line` for `session`'s agent, which hears it at the start of its next turn.
    pub(crate) fn tell(&self, session: &str, line: String) {
        let mut told = self.told.lock().unwrap_or_else(PoisonError::into_inner);
        told.entry(session.to_owned()).or_default().push(line);
    }

    /// What `session`'s agent hasn't heard yet, once.
    pub(super) fn take_told(&self, session: &str) -> Vec<String> {
        let mut told = self.told.lock().unwrap_or_else(PoisonError::into_inner);
        told.remove(session).unwrap_or_default()
    }

    /// Records the branches Core now knows of for `session`; whether they differ from before.
    pub(crate) fn said_branches(&self, session: &str, heard: BranchesReply) -> bool {
        let mut said = self.said.lock().unwrap_or_else(PoisonError::into_inner);
        // None heard yet: Core starts out knowing of no branches.
        said.insert(session.to_owned(), heard.clone())
            .unwrap_or_default()
            != heard
    }
}

/// A row, so it reaches Core in order after the session's other rows, through a dropped link.
/// `login`: the account the agent ran on, when the agent itself refused.
pub(super) fn fail(shared: &Shared, session_id: &SessionId, error: String, login: Option<LoginId>) {
    tracing::warn!(session = %session_id, %error, "session failed");
    let failed = Update::State {
        state: SessionState::Failed,
        error: Some(error),
        login_id: login,
    };
    shared.outbox.push(session_id, failed);
}

/// A session without a running agent (one a previous run left, or one that gave up its slot):
/// waits for a prompt, then reloads the agent's session; again each time it gives the slot up.
/// `login`: an account to switch to, written before the agent starts again.
pub(super) async fn resume(
    shared: Arc<Shared>,
    id: SessionId,
    mut meta: Meta,
    mut commands: mpsc::UnboundedReceiver<Command>,
    mut login: Option<Login>,
    mut pending: VecDeque<Turn>,
) {
    loop {
        let mut mode = meta.mode.clone();
        let prompt = loop {
            if let Some(turn) = pending.pop_front() {
                break turn;
            }
            match commands.recv().await {
                // Closed: Core ended it, or the machine is stopping, when it resumes at the next start
                // on this login (2026-12-26: idle sessions lost theirs at every restart).
                None => {
                    if !crate::session::stopping() {
                        forget(&shared, &id);
                    }
                    return;
                }
                Some(Command::Prompt(turn)) => break turn,
                Some(Command::Mode(chosen)) => mode = Some(chosen),
                Some(Command::Login {
                    login: switch,
                    note,
                }) => {
                    shared.outbox.push(&id, Update::Note { text: note });
                    login = switch.or(login);
                }
                Some(_) => {}
            }
        };
        let start = SessionStart {
            session_id: id.clone(),
            agent: meta.agent.clone(),
            repo_url: meta.repo_url.clone(),
            repos: meta.repos.clone(),
            focus: meta.focus.clone(),
            branch: meta.branch.clone(),
            base: meta.base.clone(),
            prompt: prompt.text,
            mode,
            // The resumed agent session keeps the model it was started with.
            model: None,
            env: BTreeMap::new(),
            login: login.take(),
            github: None,
            resume: Some(Resume {
                acp_session_id: meta.acp_id.clone(),
            }),
            // A resumed agent already has its instructions.
            branch_prefix: None,
            notes: meta.notes,
            brief: meta.brief.clone(),
        };
        let queued = std::mem::take(&mut pending);
        let turns = (prompt.images, queued);
        match serve(Arc::clone(&shared), start, commands, turns, meta.told).await {
            Some(((parked, still), switch, left)) => {
                (meta, commands, login, pending) = (parked, still, switch, left);
            }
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
    let turns = (images, VecDeque::new());
    if let Some(((meta, commands), login, pending)) =
        serve(Arc::clone(&shared), start, commands, turns, false).await
    {
        resume(shared, id, meta, commands, login, pending).await;
    }
}

/// Runs the agent while the session holds a slot. Returns what resuming needs when it gave the
/// slot up while idle, or stopped its agent to switch accounts (with that account); nothing once
/// it ended or failed. `turns`: the first prompt's images, and the prompts queued behind it.
/// `told`: its agent was told the Brain's page already (`Meta::told`).
async fn serve(
    shared: Arc<Shared>,
    start: SessionStart,
    commands: mpsc::UnboundedReceiver<Command>,
    (images, queued): (Vec<Value>, VecDeque<Turn>),
    told: bool,
) -> Option<(Parked, Option<Login>, VecDeque<Turn>)> {
    let id = start.session_id.clone();
    let _slot = shared.slot().await;
    let mut session = match Session::open(Arc::clone(&shared), &start, commands, told).await {
        Ok(session) => session,
        // It couldn't start because the machine is stopping: it resumes at the next start.
        Err(_) if crate::session::stopping() => return None,
        Err(stop) => {
            // It never ran: Core's login and tokens go now, not at the next machine start.
            forget(&shared, &id);
            match stop {
                Stop::Failed(error) => fail(&shared, &id, error, None),
                Stop::Refused { error, login } => fail(&shared, &id, error, login),
                Stop::Ended | Stop::Parked | Stop::Switch(..) => {}
            }
            return None;
        }
    };
    session.queued = queued;
    let result = session
        .serve(Turn {
            text: start.prompt,
            images,
        })
        .await;
    // Before its login folder can go: the refreshed login is read from there.
    if let Some(written) = session.written.take() {
        let state = crate::state::State::at(&shared.dir);
        let _ = tokio::task::spawn_blocking(move || crate::logins::upload(&state, &written)).await;
    }
    // Stopped with the machine (its agent died, or Core's channel closed, which reads as Ended):
    // the session resumes at the next start, on this login.
    if matches!(result, Err(Stop::Failed(_) | Stop::Ended)) && crate::session::stopping() {
        return None;
    }
    if !matches!(result, Err(Stop::Parked | Stop::Switch(..))) {
        forget(&shared, &id);
    }
    match result {
        Err(Stop::Failed(error)) => {
            fail(&shared, &id, error, None);
            None
        }
        Err(Stop::Refused { error, login }) => {
            fail(&shared, &id, error, login);
            None
        }
        // Dropping the session stops its agent; the slot goes with `_slot`.
        Err(Stop::Parked) => {
            tracing::info!(session = %id, "stopped its agent while idle (to free its slot, or idle too long); the next prompt resumes it");
            Some((session.park(), None, VecDeque::new()))
        }
        Err(Stop::Switch(login, pending)) => {
            tracing::info!(session = %id, "stopped its agent to switch accounts");
            Some((session.park(), Some(login), pending))
        }
        Ok(()) | Err(Stop::Ended) => None,
    }
}

/// Removes what Core lent a session, its login and GitHub tokens, once it is done with them, and
/// what its agent was still to hear.
fn forget(shared: &Shared, id: &SessionId) {
    crate::logins::forget(&shared.dir, id.as_str());
    crate::github::forget(&shared.dir, id.as_str());
    shared.take_told(id.as_str());
}

#[cfg(test)]
mod tests {
    use super::super::Sessions;
    use super::*;
    use crate::state::Config;

    async fn settles(sessions: &Sessions, want: usize) {
        for _ in 0..100 {
            if sessions.shared.slots.available_permits() == want {
                return;
            }
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
        panic!(
            "{} slots, not {want}",
            sessions.shared.slots.available_permits()
        );
    }

    #[tokio::test]
    async fn slots_shrink_and_grow_back_to_the_count_asked() {
        let dir = tempfile::tempdir().unwrap();
        let config = Config {
            max_sessions: 8,
            agents: Default::default(),
        };
        let (up, _from) = mpsc::channel(8);
        let mut sessions = Sessions::new(dir.path(), config, "ak_run_secret", up);
        sessions.resize(2);
        settles(&sessions, 2).await;
        sessions.resize(8);
        settles(&sessions, 8).await;
        // A shrink still waiting (every slot busy) is undone too.
        let busy = Arc::clone(&sessions.shared.slots)
            .acquire_many_owned(8)
            .await
            .unwrap();
        sessions.resize(2);
        sessions.resize(8);
        drop(busy);
        settles(&sessions, 8).await;
        sessions.resize(12);
        settles(&sessions, 12).await;
    }

    #[tokio::test]
    async fn what_an_agent_is_told_is_heard_once_and_goes_with_the_session() {
        let dir = tempfile::tempdir().unwrap();
        let config = Config {
            max_sessions: 1,
            agents: Default::default(),
        };
        let (up, _from) = mpsc::channel(8);
        let sessions = Sessions::new(dir.path(), config, "ak_run_secret", up);
        let shared = &sessions.shared;
        shared.tell("ses_1", "pushed".into());
        shared.tell("ses_1", "opened".into());
        assert_eq!(shared.take_told("ses_1"), ["pushed", "opened"]);
        assert!(shared.take_told("ses_1").is_empty());
        let id = SessionId::generate();
        shared.tell(id.as_str(), "pushed".into());
        forget(shared, &id);
        assert!(shared.told.lock().unwrap().is_empty());
    }
}
