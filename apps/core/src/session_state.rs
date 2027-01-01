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

use ainkrad_protocol::api::{self, SessionState, Update, Usage};
use serde_json::Value;

use crate::models::{Session, SessionRepo, State};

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
            Update::TurnEnd { usage, .. } => {
                if let Some(usage) = usage {
                    add_tokens(session, usage);
                }
                move_to(session, State::Waiting);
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
    // A step only describes work in progress; a new turn starts without one.
    if !matches!(to, State::Working | State::Asking) {
        session.clear_step();
    }
    true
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
mod tests {
    use super::*;
    use serde_json::json;

    fn session(state: State) -> Snapshot {
        Snapshot {
            state,
            title: "Fix it".into(),
            pending_ask: None,
            usage: None,
            error: None,
            step: None,
            step_call: None,
            branch: None,
            branches: Vec::new(),
            repos: Vec::new(),
            focus: None,
        }
    }

    fn row(update: Value) -> Update {
        serde_json::from_value(update).unwrap()
    }

    fn ask() -> Update {
        row(json!({ "kind": "ask", "data": { "ask_id": "a1", "tool_call": {}, "options": [] } }))
    }

    fn acp(data: Value) -> Update {
        row(json!({ "kind": "acp", "data": data }))
    }

    #[test]
    fn a_long_command_step_is_one_short_line() {
        let mut s = session(State::Working);
        let command = format!(
            "cargo test --workspace {}\nsecond line",
            "-p crate ".repeat(30)
        );
        apply(
            &mut s,
            Input::Row(&acp(
                json!({ "sessionUpdate": "tool_call", "toolCallId": "t", "title": command }),
            )),
        );
        let step = s.step.unwrap();
        assert!(step.chars().count() <= 61 && !step.contains('\n') && step.ends_with('…'));
    }

    #[test]
    fn only_its_own_call_renames_the_step() {
        let mut s = session(State::Working);
        let call = |id: &str, title: &str| {
            acp(json!({ "sessionUpdate": "tool_call", "toolCallId": id, "title": title }))
        };
        let update = |id: &str, title: &str| {
            acp(json!({ "sessionUpdate": "tool_call_update", "toolCallId": id, "title": title }))
        };
        apply(&mut s, Input::Row(&call("a", "Read File")));
        apply(&mut s, Input::Row(&call("b", "Run tests")));
        apply(&mut s, Input::Row(&update("a", "Read README.md")));
        assert_eq!(s.step.as_deref(), Some("Run tests"));
        apply(&mut s, Input::Row(&update("b", "Run cargo test")));
        assert_eq!(s.step.as_deref(), Some("Run cargo test"));
        // A machine restart mid-turn ends the step with the turn.
        apply(&mut s, Input::Machine(&SessionState::Interrupted, None));
        assert_eq!((s.step, s.step_call), (None, None));
    }

    #[test]
    fn the_step_follows_tool_calls_while_it_works() {
        let mut s = session(State::Working);
        let call = |title: &str| {
            row(
                json!({ "kind": "acp", "data": { "sessionUpdate": "tool_call", "toolCallId": "t", "title": title } }),
            )
        };
        assert!(apply(&mut s, Input::Row(&call("Edit README.md"))));
        assert_eq!(s.step.as_deref(), Some("Edit README.md"));
        let update = row(
            json!({ "kind": "acp", "data": { "sessionUpdate": "tool_call_update", "toolCallId": "t", "status": "completed" } }),
        );
        apply(&mut s, Input::Row(&update));
        assert_eq!(s.step.as_deref(), Some("Edit README.md"));
        apply(&mut s, Input::Row(&call("  ")));
        assert_eq!(s.step.as_deref(), Some("Edit README.md"));
        apply(&mut s, Input::Row(&ask()));
        assert_eq!(s.step.as_deref(), Some("Edit README.md"));
        apply(
            &mut s,
            Input::Row(&row(
                json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn" } }),
            )),
        );
        assert_eq!((s.state, s.step.as_deref()), (State::Waiting, None));
        // Waiting, a stray tool call doesn't bring a step back.
        apply(&mut s, Input::Row(&call("Run tests")));
        assert_eq!(s.step, None);
    }

    #[test]
    fn a_turn_moves_through_its_states() {
        let mut s = session(State::Starting);
        assert!(apply(
            &mut s,
            Input::Row(&row(
                json!({ "kind": "user", "data": { "text": "Fix it" } })
            ))
        ));
        assert_eq!(s.state, State::Working);
        apply(&mut s, Input::Row(&ask()));
        assert_eq!(
            (s.state, pending_ask_id(&s.pending_ask).as_deref()),
            (State::Asking, Some("a1"))
        );
        apply(
            &mut s,
            Input::Row(&row(
                json!({ "kind": "answer", "data": { "ask_id": "a1", "option_id": "o" } }),
            )),
        );
        assert_eq!((s.state, s.pending_ask.is_none()), (State::Working, true));
        let end = row(
            json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn", "usage": { "inputTokens": 8, "outputTokens": 643, "cachedReadTokens": 900, "cachedWriteTokens": 100 } } }),
        );
        apply(&mut s, Input::Row(&end));
        apply(&mut s, Input::Row(&end));
        assert_eq!(s.state, State::Waiting);
        assert_eq!(
            s.usage(),
            Usage {
                input: 16,
                output: 1286,
                cached: 2000,
                cost_usd: None
            }
        );
    }

    #[test]
    fn the_agent_names_the_session_and_reports_cost() {
        let mut s = session(State::Starting);
        apply(
            &mut s,
            Input::Row(&row(
                json!({ "kind": "acp", "data": { "sessionUpdate": "session_info_update", "title": "README and notes task list" } }),
            )),
        );
        apply(
            &mut s,
            Input::Row(&row(
                json!({ "kind": "acp", "data": { "sessionUpdate": "usage_update", "used": 1, "size": 2, "cost": { "amount": 0.04, "currency": "USD" } } }),
            )),
        );
        assert_eq!(
            (s.state, s.title.as_str()),
            (State::Working, "README and notes task list")
        );
        assert_eq!(s.usage().cost_usd, Some(0.04));
        // ACP's cost is a total: a later one replaces it.
        let cost = |amount: f64, meta: Value| {
            row(
                json!({ "kind": "acp", "data": { "sessionUpdate": "usage_update", "used": 1, "size": 2,
                "cost": { "amount": amount, "currency": "USD" }, "_meta": meta } }),
            )
        };
        apply(&mut s, Input::Row(&cost(0.25, json!({}))));
        assert_eq!(s.usage().cost_usd, Some(0.25));
        // Claude's adapter reports each turn's own cost: they add up.
        apply(
            &mut s,
            Input::Row(&cost(0.5, json!({ "_claude/model": "opus" }))),
        );
        assert_eq!(s.usage().cost_usd, Some(0.75));
        // An update that changes nothing the API shows reports no change.
        assert!(!apply(
            &mut s,
            Input::Row(&row(
                json!({ "kind": "acp", "data": { "sessionUpdate": "agent_message_chunk" } })
            ))
        ));
    }

    #[test]
    fn the_machine_reports_failure_and_restarts() {
        let mut s = session(State::Starting);
        apply(
            &mut s,
            Input::Machine(&SessionState::Failed, Some("claude isn't logged in")),
        );
        assert_eq!(
            (s.state, s.error.as_deref()),
            (State::Failed, Some("claude isn't logged in"))
        );
        apply(&mut s, Input::Machine(&SessionState::Working, None));
        assert_eq!(s.state, State::Failed, "failed only moves to ended");

        let mut s = session(State::Asking);
        apply(&mut s, Input::Row(&ask()));
        apply(&mut s, Input::Machine(&SessionState::Interrupted, None));
        assert_eq!(
            (s.state, s.pending_ask.is_none()),
            (State::Interrupted, true)
        );
        apply(
            &mut s,
            Input::Machine(&SessionState::Unknown("paused".into()), None),
        );
        assert_eq!(s.state, State::Interrupted);
    }

    #[test]
    fn a_title_keeps_the_repos_own_case() {
        assert_eq!(
            repo_case("Ainkrad-sandbox src file overview", &["ainkrad-sandbox"]),
            "ainkrad-sandbox src file overview"
        );
        assert_eq!(repo_case("Fix the login", &[]), "Fix the login");
        assert_eq!(
            repo_case("Live-pass.txt in ainkrad-sandbox", &["ainkrad-sandbox"]),
            "live-pass.txt in ainkrad-sandbox"
        );
        assert_eq!(repo_case("README.md cleanup", &[]), "README.md cleanup");
        assert_eq!(repo_case("Fix e.g. typos", &[]), "Fix e.g. typos");
    }

    #[test]
    fn ended_is_final() {
        let mut s = session(State::Ended);
        for update in [
            ask(),
            row(json!({ "kind": "turn_end", "data": { "stop_reason": "x" } })),
        ] {
            apply(&mut s, Input::Row(&update));
        }
        apply(&mut s, Input::Machine(&SessionState::Working, None));
        assert_eq!((s.state, s.pending_ask.is_none()), (State::Ended, true));
    }

    #[test]
    fn actions_follow_the_state() {
        use State::*;
        assert!(allows(Waiting, Action::Prompt) && allows(Interrupted, Action::Prompt));
        assert!(!allows(Working, Action::Prompt) && !allows(Starting, Action::Prompt));
        assert!(allows(Asking, Action::Answer) && !allows(Waiting, Action::Answer));
        assert!(allows(Working, Action::Cancel) && !allows(Waiting, Action::Cancel));
        assert!(allows(Failed, Action::End) && !allows(Ended, Action::End));
        assert!(!allows(Ended, Action::Mode) && !allows(Starting, Action::Diff));
        assert!(allows(Ended, Action::Files) && !allows(Working, Action::Files));
    }
}
