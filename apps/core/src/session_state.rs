//! How a session's state follows what happens (Core spec §Session states). Pure: no database, so
//! every transition is unit-tested.
//!
//! ```text
//! starting --(acp started)--> working --(turn_end)--> waiting --(prompt)--> working
//! working --(ask)--> asking --(answer)--> working
//! any --(machine restart mid-turn)--> interrupted --(prompt)--> working
//! any --(end)--> ended        starting --(start error)--> failed
//! ```
//!
//! `ended` is final; `failed` only moves to `ended`.
//!
//! A turn that ends with work of its own still running (`busy`) stays `working`: the machine
//! sends another `turn_end` once that is over. A `waiting` session that didn't simply finish
//! says so in `needs`: its agent was refused, or its last words ask something of the person.

use ainkrad_protocol::api::{self, NeedsKind, SessionState, Update, Usage};
use serde_json::Value;

use crate::login_switch::Refusal;
use crate::models::{Session, SessionRepo, State};

/// The longest line kept of an agent's own failure.
const FAILURE: usize = 160;

/// The fields of a session that its state logic changes.
#[derive(Clone, Debug, PartialEq)]
pub struct Snapshot {
    pub state: State,
    pub title: String,
    pub pending_ask: Option<Value>,
    pub usage: Option<Value>,
    pub error: Option<String>,
    /// What it is doing right now: its latest tool call's title, while it works.
    pub step: Option<String>,
    /// The tool call that set `step`: only its own updates may rename it (parallel calls interleave).
    pub step_call: Option<String>,
    /// The branch checked out (across repos, the focused repo's, else the first one's).
    pub branch: Option<String>,
    /// The branches it made, with their repos and pull requests.
    pub branches: Vec<api::SessionBranch>,
    /// Its repos, each with the branch checked out there.
    pub repos: Vec<SessionRepo>,
    /// The focused repo: read here, never changed.
    pub focus: Option<String>,
    /// What it needs from the person, once it stopped without finishing.
    pub needs: Option<api::Needs>,
}

impl Snapshot {
    fn clear_step(&mut self) {
        self.step = None;
        self.step_call = None;
    }

    pub fn of(session: &Session) -> Self {
        Self {
            state: session.state,
            title: session.title.clone(),
            pending_ask: session.pending_ask.clone(),
            usage: session.usage.clone(),
            error: session.error.clone(),
            step: session.step.clone(),
            step_call: session.step_call.clone(),
            branch: session.branch.clone(),
            branches: session.branches.0.clone(),
            repos: session.repos.0.clone(),
            focus: session.focus.clone(),
            needs: (session.needs.clone()).and_then(|needs| serde_json::from_value(needs).ok()),
        }
    }

    /// Tokens and cost as the API shows them.
    pub fn usage(&self) -> Usage {
        self.usage
            .clone()
            .and_then(|usage| serde_json::from_value(usage).ok())
            .unwrap_or_default()
    }
}

/// Something that moves a session.
pub enum Input<'a> {
    /// A history row from the machine.
    Row(&'a Update),
    /// The machine reported a state (`session.state`, or its hello).
    Machine(&'a SessionState, Option<&'a str>),
}

/// What a person asks a session to do.
#[derive(Clone, Copy)]
pub enum Action {
    Prompt,
    Answer,
    Cancel,
    Mode,
    End,
    Diff,
    /// Change its files from outside the agent (rewind, revert, push, rename): only while the
    /// agent isn't working on them.
    Files,
}

/// Whether `action` makes sense in `state`; otherwise the API answers 409.
pub fn allows(state: State, action: Action) -> bool {
    use State::*;
    match action {
        Action::Prompt => matches!(state, Waiting | Interrupted),
        Action::Answer => state == Asking,
        Action::Cancel => matches!(state, Working | Asking),
        Action::Mode => !matches!(state, Ended | Failed),
        Action::End => state != Ended,
        Action::Diff => state != Starting,
        Action::Files => !matches!(state, Starting | Working | Asking),
    }
}

/// Applies `input` to the session. Returns whether anything the API shows changed.
pub fn apply(session: &mut Snapshot, input: Input) -> bool {
    let before = session.clone();
    match input {
        Input::Machine(state, error) => machine_state(session, state, error),
        Input::Row(update) => match update {
            Update::User { .. } => {
                move_to(session, State::Working);
                session.clear_step();
            }
            Update::Acp(acp) => acp_update(session, acp),
            Update::Ask(ask) => {
                move_to(session, State::Asking);
                if session.state == State::Asking {
                    session.pending_ask = serde_json::to_value(ask).ok();
                }
            }
            Update::Answer { .. } => {
                move_to(session, State::Working);
            }
            Update::TurnEnd {
                usage,
                error,
                busy,
                needs,
                ..
            } => {
                if let Some(usage) = usage {
                    add_tokens(session, usage);
                }
                // Work of its own goes on: it keeps working until the machine says that is over.
                if !busy && move_to(session, State::Waiting) {
                    session.needs = stopped(error.as_deref(), needs.as_ref());
                }
            }
            Update::State { state, error, .. } => machine_state(session, state, error.as_deref()),
            Update::Branches {
                current,
                names,
                bases,
                repos,
            } => session.branches(current.clone(), names, bases, repos),
            Update::Gap { .. } | Update::Note { .. } | Update::Unknown { .. } => {}
        },
    }
    *session != before
}

fn machine_state(session: &mut Snapshot, state: &SessionState, error: Option<&str>) {
    let to = match state {
        SessionState::Starting => State::Starting,
        SessionState::Working => State::Working,
        SessionState::Waiting => State::Waiting,
        SessionState::Asking => State::Asking,
        SessionState::Interrupted => State::Interrupted,
        SessionState::Ended => State::Ended,
        SessionState::Failed => State::Failed,
        SessionState::Unknown(_) => return,
    };
    let moved = move_to(session, to);
    if moved && to == State::Failed {
        session.error = error.map(str::to_owned);
    }
}

/// Moves to `to` unless the session is over. An open ask only lives in `asking`.
fn move_to(session: &mut Snapshot, to: State) -> bool {
    match session.state {
        State::Ended => return false,
        State::Failed if to != State::Ended => return false,
        _ => {}
    }
    session.state = to;
    if to != State::Asking {
        session.pending_ask = None;
    }
    // Only a session that waits needs something; the turn's end that made it wait says what.
    if to != State::Waiting {
        session.needs = None;
    }
    // A step only describes work in progress; a new turn starts without one.
    if !matches!(to, State::Working | State::Asking) {
        session.clear_step();
    }
    true
}

/// Why a turn that ended isn't simply done: its agent's refusal in plain words, else what the
/// agent's last words ask (`asked`, read by the machine).
fn stopped(error: Option<&str>, asked: Option<&api::Needs>) -> Option<api::Needs> {
    let Some(error) = error else {
        return asked.cloned();
    };
    let (kind, text) = match crate::login_switch::refusal(error) {
        Some(Refusal::Limited(_)) => (
            NeedsKind::Blocked,
            "Its account is at its usage limit. Send your message again on another account, or \
             once the limit resets."
                .to_owned(),
        ),
        Some(Refusal::Expired) => (
            NeedsKind::Blocked,
            "Its account was refused. Add it again in Settings, then send your message again."
                .to_owned(),
        ),
        // The agent's own words, one line of them: the whole of it stays in the turn's row.
        None => {
            let line = error.trim().lines().next().unwrap_or_default().trim();
            let text = match line.char_indices().nth(FAILURE) {
                Some((end, _)) => format!("{}…", line[..end].trim_end()),
                None => line.to_owned(),
            };
            (NeedsKind::Failed, text)
        }
    };
    Some(api::Needs { kind, text })
}

/// Each word that is one of the session's repo names in another case gets the repo's own: agents
/// start a title with a capital, so "ainkrad-sandbox" read "Ainkrad-sandbox" (2026-12-25 walk). A
/// first word that is a file or path ("Live-pass.txt") gets its small letter back the same way.
fn repo_case(title: &str, repos: &[&str]) -> String {
    title
        .split(' ')
        .enumerate()
        .map(|(i, word)| {
            if let Some(repo) = repos.iter().find(|repo| repo.eq_ignore_ascii_case(word)) {
                return (*repo).to_owned();
            }
            let mut chars = word.chars();
            match chars.next() {
                Some(first)
                    if i == 0
                        && word.contains(['.', '/', '_'])
                        && !chars.as_str().chars().any(char::is_uppercase) =>
                {
                    first.to_lowercase().chain(chars).collect()
                }
                _ => word.to_owned(),
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

/// The agent named the session, or reported its cost. Any agent update means it started.
fn acp_update(session: &mut Snapshot, acp: &Value) {
    if session.state == State::Starting {
        move_to(session, State::Working);
    }
    match acp["sessionUpdate"].as_str() {
        Some("session_info_update") => {
            if let Some(title) = acp["title"]
                .as_str()
                .filter(|title| !title.trim().is_empty())
            {
                let names: Vec<&str> = session.repos.iter().map(|r| r.name.as_str()).collect();
                session.title = repo_case(&crate::sessions::title_for(title), &names);
            }
        }
        // A new call becomes the step; its own update may name it better ("Read File", then "Read README.md").
        Some(kind @ ("tool_call" | "tool_call_update")) => {
            let call = acp["toolCallId"].as_str();
            let title = acp["title"].as_str().filter(|t| !t.trim().is_empty());
            let own =
                kind == "tool_call" || (call.is_some() && call == session.step_call.as_deref());
            if let Some(title) = title
                && own
                && matches!(session.state, State::Working | State::Asking)
            {
                // A shell call's title is its whole command: one short line, like a session's title.
                session.step = Some(crate::sessions::title_for(title));
                session.step_call = call.map(str::to_owned);
            }
        }
        Some("usage_update") => {
            if let Some(cost) = acp["cost"]["amount"].as_f64() {
                // ACP's cost is the session's total, but Claude's adapter sends each turn's own cost,
                // once per turn, tagged `_claude/…`: those add up.
                let per_turn = acp["_meta"]
                    .as_object()
                    .is_some_and(|meta| meta.keys().any(|key| key.starts_with("_claude/")));
                with_usage(session, |usage| {
                    usage.cost_usd = Some(if per_turn {
                        usage.cost_usd.unwrap_or(0.0) + cost
                    } else {
                        cost
                    });
                });
            }
        }
        _ => {}
    }
}

fn add_tokens(session: &mut Snapshot, usage: &Value) {
    let tokens = |key: &str| usage[key].as_u64().unwrap_or(0);
    let (input, output) = (tokens("inputTokens"), tokens("outputTokens"));
    let cached = tokens("cachedReadTokens") + tokens("cachedWriteTokens");
    with_usage(session, |usage| {
        usage.input += input;
        usage.output += output;
        usage.cached += cached;
    });
}

fn with_usage(session: &mut Snapshot, change: impl FnOnce(&mut Usage)) {
    let mut usage = session.usage();
    change(&mut usage);
    session.usage = serde_json::to_value(usage).ok();
}

/// The API shape of a pending ask, for the answer check.
pub fn pending_ask_id(pending_ask: &Option<Value>) -> Option<String> {
    Some(pending(pending_ask)?.ask_id)
}

pub fn pending(pending_ask: &Option<Value>) -> Option<api::Ask> {
    serde_json::from_value(pending_ask.clone()?).ok()
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests;
