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

use ainkrad_protocol::api::{self, RepoBranches, SessionState, Update, Usage};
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
    pub fn of(session: &Session) -> Self {
        Self {
            state: session.state,
            title: session.title.clone(),
            pending_ask: session.pending_ask.clone(),
            usage: session.usage.clone(),
            error: session.error.clone(),
            branch: session.branch.clone(),
            branches: session.branches.0.clone(),
            repos: session.repos.0.clone(),
            focus: session.focus.clone(),
        }
    }

    /// Takes the branches the machine reports: a single repo's in `current` and `names`, or each
    /// repo's in `repos` across repos.
    pub fn branches(&mut self, current: Option<String>, names: &[String], repos: &[RepoBranches]) {
        if repos.is_empty() {
            let only = self.repos.first().map(|repo| repo.name.clone());
            self.take(only.as_deref(), current.clone(), names);
            self.branch = current;
            return;
        }
        for reported in repos {
            self.take(
                Some(&reported.repo),
                reported.current.clone(),
                &reported.names,
            );
        }
        let focused = self
            .repos
            .iter()
            .find(|repo| self.focus.as_ref() == Some(&repo.name))
            .and_then(|repo| repo.current.clone());
        self.branch = focused.or_else(|| self.repos.iter().find_map(|repo| repo.current.clone()));
    }

    /// One repo's branches: new ones join the end of the list, gone ones leave it unless they
    /// have a pull request, which outlives its local branch.
    fn take(&mut self, repo: Option<&str>, current: Option<String>, names: &[String]) {
        let here = |branch: &api::SessionBranch| branch.repo.as_deref() == repo;
        self.branches
            .retain(|b| !here(b) || b.pr_url.is_some() || names.contains(&b.name));
        for name in names {
            if !self.branches.iter().any(|b| here(b) && &b.name == name) {
                self.branches.push(api::SessionBranch {
                    repo: repo.map(str::to_owned),
                    name: name.clone(),
                    pr_url: None,
                });
            }
        }
        if let Some(stored) = self
            .repos
            .iter_mut()
            .find(|r| Some(r.name.as_str()) == repo)
        {
            stored.current = current;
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
            Update::State { state, error } => machine_state(session, state, error.as_deref()),
            Update::Branches {
                current,
                names,
                repos,
            } => session.branches(current.clone(), names, repos),
            Update::Gap { .. } | Update::Unknown { .. } => {}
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
    true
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
                session.title = crate::sessions::title_for(title);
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
            branch: None,
            branches: Vec::new(),
            repos: Vec::new(),
            focus: None,
        }
    }

    #[test]
    fn branches_follow_the_machine_and_pull_requests_stay() {
        let mut s = session(State::Working);
        let names = |list: &[&str]| list.iter().map(|n| (*n).to_owned()).collect::<Vec<_>>();
        apply(
            &mut s,
            Input::Row(&row(
                json!({ "kind": "branches", "data": { "current": "feat/a", "names": ["feat/a"] } }),
            )),
        );
        s.branches[0].pr_url = Some("https://github.com/o/r/pull/1".into());
        s.branches(Some("fix/b".into()), &names(&["fix/b", "docs/c"]), &[]);
        let listed: Vec<_> = s.branches.iter().map(|b| b.name.as_str()).collect();
        // feat/a was deleted locally, but its pull request keeps it listed.
        assert_eq!(listed, ["feat/a", "fix/b", "docs/c"]);
        assert_eq!(s.branch.as_deref(), Some("fix/b"));
        s.branches(None, &[], &[]);
        assert_eq!(s.branches.len(), 1);
        assert_eq!(s.branch, None);
    }

    #[test]
    fn branches_across_repos_keep_their_repo_and_the_focus_leads() {
        let repo = |name: &str| SessionRepo {
            name: name.into(),
            url: format!("https://github.com/o/{name}.git"),
            base: "main".into(),
            current: None,
        };
        let mut s = session(State::Working);
        s.repos = vec![repo("api"), repo("web")];
        s.focus = Some("web".into());
        apply(
            &mut s,
            Input::Row(&row(
                json!({ "kind": "branches", "data": { "names": [], "repos": [
                { "repo": "api", "current": "feat/x", "names": ["feat/x"] },
                { "repo": "web", "current": "feat/y", "names": ["feat/y"] } ] } }),
            )),
        );
        let listed: Vec<_> = (s.branches.iter())
            .map(|b| (b.repo.as_deref(), b.name.as_str()))
            .collect();
        assert_eq!(listed, [(Some("api"), "feat/x"), (Some("web"), "feat/y")]);
        assert_eq!(s.branch.as_deref(), Some("feat/y"));
        // A report for one repo leaves the other's branches as they were.
        let api = RepoBranches {
            repo: "api".into(),
            current: None,
            names: vec![],
        };
        s.branches(None, &[], &[api]);
        assert_eq!(s.branches.len(), 1);
        assert_eq!(
            (s.repos[0].current.as_deref(), s.branch.as_deref()),
            (None, Some("feat/y"))
        );
    }

    fn row(update: Value) -> Update {
        serde_json::from_value(update).unwrap()
    }

    fn ask() -> Update {
        row(json!({ "kind": "ask", "data": { "ask_id": "a1", "tool_call": {}, "options": [] } }))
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
