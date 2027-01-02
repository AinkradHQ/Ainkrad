//! Whether a session's permission request is answered for the person. An edit that stays inside
//! the session's folder can be. A command is only ever suggested, once they allowed its kind
//! ([`shape`]) a few times. Everything else waits. Nothing is answered unless they are away and the kind
//! acts, and a session they keep refusing, or one that took something in from outside its
//! folder, is theirs alone from then on.

use ainkrad_decide::{Choice, Ranking, Rules};
use ainkrad_protocol::api;
use laravel::db;
use laravel::model::update;
use serde::{Deserialize, Serialize};

use super::{Kind, Made, away, trust};
use crate::event_log;
use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::{Ask, Decision, Level, Session};
use crate::session_state;
use crate::session_updates;

mod shape;

/// The kind.
pub const KIND: Kind = Kind {
    id: "ask.permission",
    title: "Whether a session's request is allowed for you",
    rules: 1,
    // Nothing answered these before: there is nothing to watch.
    first: Level::Suggest,
    shown: true,
    asks: None,
    again: |facts| Some(decide(&serde_json::from_value(facts.clone()).ok()?)),
};

const ALLOW: &str = "allow";
const WAIT: &str = "wait";
const ANSWERS: [Answer; 2] = [Answer(ALLOW, "Allow once"), Answer(WAIT, "Wait for you")];

/// Times the person allowed a command of that kind in a project before it is suggested.
const KNOWN: u32 = 3;
/// Refusals in all after which a session's requests all wait for the person.
const REFUSALS: usize = 20;

/// [`Session::answers_stopped`]: the person refused it too often.
const REFUSED: &str = "refused";
/// [`Session::answers_stopped`]: it took something in from outside its folder.
const OUTSIDE: &str = "outside";

struct Answer(&'static str, &'static str);

impl Choice for Answer {
    fn id(&self) -> &str {
        self.0
    }
    fn label(&self) -> &str {
        self.1
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Tool {
    Edit,
    Command,
    /// The agent's plan, to approve before it starts on it.
    Plan,
    Other,
}

/// What the rules are given.
#[derive(Debug, Serialize, Deserialize)]
pub struct Facts {
    /// The request's id in its session.
    ask: String,
    tool: Tool,
    /// An edit: its machine says every file is inside the session's folder, and none runs by
    /// itself or holds secrets.
    inside: bool,
    /// The agent offers to allow it just once.
    once: bool,
    /// The session is in Plan mode: it is there to plan, and changes nothing without the person.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    plans: bool,
    project: String,
    /// A command, as the agent wrote it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    command: Option<String>,
    /// Its kind ([`shape::of`]), when it has one: what the two counts go by. Without one they go
    /// by the very same text.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    shape: Option<String>,
    /// How often the person allowed a command of that kind in the project, and refused one.
    allowed: u32,
    refused: u32,
    /// Why none of the session's requests is answered any more.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    stopped: Option<String>,
}

/// Decides: allow once when nothing speaks against it, else it waits for the person.
pub fn decide(facts: &Facts) -> Ranking {
    let why_not = why_not(facts);
    Rules::new()
        .filter("It waits for you.", move |answer: &Answer| {
            why_not.clone().filter(|_| answer.0 == ALLOW)
        })
        .score("allowed", |answer| i64::from(answer.0 == ALLOW))
        .rank(&ANSWERS)
}

/// Why the request isn't allowed for the person.
fn why_not(facts: &Facts) -> Option<String> {
    let why = match (facts.stopped.as_deref(), facts.tool) {
        // Said first: a plan waits for the person whatever the session did before, and "took
        // something in from outside" read as the reason a plan wasn't approved for them.
        (_, Tool::Plan) => "A plan is yours to approve",
        (Some(OUTSIDE), _) => "This session took something in from outside its folder",
        (Some(_), _) => "You refused this session's requests too often",
        (None, _) if facts.plans => {
            "The session is in Plan mode, where nothing changes without you"
        }
        (None, _) if !facts.once => "It can't be allowed just once",
        (None, Tool::Other) => "Neither an edit inside the session's folder nor a command you know",
        (None, Tool::Edit) if !facts.inside => {
            "It changes a file outside the session's folder, or one that runs by itself"
        }
        (None, Tool::Command) if facts.refused > 0 => {
            return Some(match &facts.shape {
                Some(shape) => format!("You refused a `{shape}` command before"),
                None => "You refused this command before".to_owned(),
            });
        }
        (None, Tool::Command) if facts.allowed < KNOWN => {
            let what = match &facts.shape {
                Some(shape) => format!("`{shape}` commands"),
                None => "this command".to_owned(),
            };
            return Some(format!(
                "You allowed {what} {} of {KNOWN} times",
                facts.allowed
            ));
        }
        (None, Tool::Edit | Tool::Command) => return None,
    };
    Some(why.to_owned())
}

async fn facts(session: &Session, ask: &api::Ask) -> laravel::Result<Facts> {
    let call = &ask.tool_call;
    let command = (call["rawInput"]["command"].as_str()).filter(|_| call["kind"] == "execute");
    let tool = match (call["kind"].as_str(), command) {
        (Some("edit"), _) => Tool::Edit,
        (Some("switch_mode"), _) => Tool::Plan,
        (_, Some(_)) => Tool::Command,
        _ => Tool::Other,
    };
    let shape = command.and_then(shape::of);
    let (allowed, refused) = match command {
        Some(command) => known(&session.project_id, command, shape.as_deref()).await?,
        None => (0, 0),
    };
    Ok(Facts {
        ask: ask.ask_id.clone(),
        tool,
        inside: ask.edits_inside,
        once: once(ask).is_some(),
        plans: plans(session.mode.as_deref()),
        project: session.project_id.clone(),
        command: command.map(str::to_owned),
        shape,
        allowed,
        refused,
        stopped: session.answers_stopped.clone(),
    })
}

/// Whether a session's mode (an id its agent offers: `plan`, Gemini's `planning`) is one that only plans.
fn plans(mode: Option<&str>) -> bool {
    mode.is_some_and(|mode| mode.to_lowercase().contains("plan"))
}

/// The option that allows `ask` just once, when its agent offers one.
pub fn once(ask: &api::Ask) -> Option<&api::AskOption> {
    ask.options
        .iter()
        .find(|option| option.kind == "allow_once")
}

/// The kind of `ask`'s command, when the person can always allow it
/// ([`crate::permission_rules`]): one plain command ([`shape`]) that its machine says runs
/// inside the session's folder.
pub fn kind(ask: &api::Ask) -> Option<String> {
    let call = &ask.tool_call;
    let command = (call["rawInput"]["command"].as_str()).filter(|_| call["kind"] == "execute")?;
    shape::of(command).filter(|_| ask.runs_inside)
}

/// Whether `kind` reads as a command's kind: what [`kind`] gives for it is itself.
pub fn is_kind(kind: &str) -> bool {
    shape::of(kind).as_deref() == Some(kind)
}

/// How often the person allowed and refused a command of `command`'s kind in `project`: one of
/// the same `shape`, or without one the very same text, where one character more is another
/// command and nothing reads into it.
// ponytail: reads the kind's whole record of the project; a column for the command when that
// gets slow.
async fn known(project: &str, command: &str, shape: Option<&str>) -> laravel::Result<(u32, u32)> {
    #[derive(db::FromRow)]
    struct Known {
        allowed: i64,
        refused: i64,
    }
    let kind = KIND.id;
    let rows = db::query!(
        "SELECT count(*) FILTER (WHERE answer = {ALLOW}) AS allowed,
                count(*) FILTER (WHERE answer = {WAIT}) AS refused
         FROM decisions
         WHERE kind = {kind} AND facts->>'project' = {project}
           AND (facts->>'command' = {command} OR facts->>'shape' = {shape})"
    )
    .select_as::<Known>()
    .await?;
    let count = |n: i64| u32::try_from(n).unwrap_or(u32::MAX);
    Ok(rows
        .first()
        .map_or((0, 0), |known| (count(known.allowed), count(known.refused))))
}

/// The option to answer `session`'s new request with, when it is answered for the person.
/// Whatever goes wrong leaves the request to them.
pub async fn pick(session: &Session, ask: &api::Ask) -> Option<String> {
    match decided(session, ask).await {
        Ok(option) => option,
        Err(error) => {
            tracing::warn!(session = session.id, %error, "couldn't decide about a request");
            None
        }
    }
}

async fn decided(session: &Session, ask: &api::Ask) -> laravel::Result<Option<String>> {
    let hub = laravel::resolve::<Hub>().await?;
    db::transaction(async |_| {
        // Under the session's lock, and only while the request is still the open one: since it
        // came in the person may have answered it, its turn may have ended, or the session may
        // have taken something in.
        let session = session_updates::locked(&session.id).await?;
        let open = session_state::pending_ask_id(&session.pending_ask);
        if open.as_deref() != Some(ask.ask_id.as_str()) {
            return Ok(None);
        }
        let facts = facts(&session, ask).await?;
        let ranking = decide(&facts);
        let away = away::read().await;
        // Only an edit is ever answered, only for a person who is away, and only when the
        // answer can reach its machine. A command is at most shown with the pick: once it ran,
        // nothing takes it back.
        let edit = facts.tool == Tool::Edit;
        let answers = edit && away.on && away.edits && hub.online(&session.runner_id);
        let level = match trust::level(&KIND).await {
            Level::Act if !answers => Level::Suggest,
            level => level,
        };
        let allows = ranking.chosen.as_deref() == Some(ALLOW);
        // Not acted on unless it is on the record. And only an edit is put to the person as a
        // decision: their answers to those are what lets the kind act, and the kind only ever
        // acts on edits. A command's pick is shown with its request and proves nothing.
        let waits = super::try_record(Made {
            kind: &KIND,
            subject: Some(&session.id),
            level,
            decider: "rules",
            pick: ranking.chosen.clone(),
            check: None,
            can_wait: edit,
            facts: &facts,
            ranking: &ranking,
            before: None,
        })
        .await?;
        Ok(once(ask)
            .filter(|_| level == Level::Act && allows && !waits)
            .map(|option| option.option_id.clone()))
    })
    .await
}

/// Whether answering `ask` with `option_id` lets the session take in something from outside
/// its folder.
pub fn lets_in(ask: &api::Ask, option_id: &str) -> bool {
    takes_in(ask) && allows(ask, option_id)
}

fn allows(ask: &api::Ask, option_id: &str) -> bool {
    (ask.options.iter())
        .any(|option| option.option_id == option_id && option.kind.starts_with("allow"))
}

/// The person answered `ask` of `session` themselves, with `option_id`: the decision about it
/// has its answer, and a session they keep refusing is theirs alone.
pub async fn answered(session: &str, ask: &api::Ask, option_id: &str) {
    let noted = async {
        let chosen = if allows(ask, option_id) { ALLOW } else { WAIT };
        let decision = match about(session, &ask.ask_id).await? {
            Some(decision) => Some(decision),
            // They were quicker than Core: recorded now, so that what they said about it (a
            // command they refused) is known the next time.
            None => {
                let Some(of) = Session::find(session).await? else {
                    return Ok(());
                };
                let facts = facts(&of, ask).await?;
                let ranking = decide(&facts);
                super::try_record(Made {
                    kind: &KIND,
                    subject: Some(session),
                    level: Level::Suggest,
                    decider: "rules",
                    pick: ranking.chosen.clone(),
                    check: None,
                    can_wait: false,
                    facts: &facts,
                    ranking: &ranking,
                    before: None,
                })
                .await?;
                about(session, &ask.ask_id).await?
            }
        };
        match decision {
            Some(decision) if decision.open => {
                let decision = super::answer(&decision.id, chosen).await?;
                super::checked(&decision).await;
            }
            // It wasn't put to them: what they did is kept, and proves nothing about the pick.
            Some(mut decision) if decision.answer.is_none() => {
                db::transaction(async |_| {
                    update!(decision {
                        answer: Some(chosen.to_owned()),
                        answered_at: Some(laravel::now().timestamp()),
                    })
                    .await?;
                    event_log::append("decision.answered", &decision.id, decision.to_api()).await
                })
                .await?;
            }
            _ => {}
        }
        refused_too_often(session).await
    };
    let noted: laravel::Result<()> = noted.await;
    if let Err(error) = noted {
        tracing::warn!(session, %error, "couldn't note the answer to a request");
    }
}

/// The decision about the request `ask` of `session`.
async fn about(session: &str, ask: &str) -> laravel::Result<Option<Decision>> {
    let kind = KIND.id;
    let id = db::query!(
        "SELECT id FROM decisions
         WHERE kind = {kind} AND subject = {session} AND facts->>'ask' = {ask}
         ORDER BY id DESC LIMIT 1"
    )
    .scalar::<String>()
    .await?;
    match id {
        Some(id) => Decision::query().filter(Decision::id.eq(id)).first().await,
        None => Ok(None),
    }
}

/// Core allowed the request `ask` of `session`, and the answer didn't reach its machine: while
/// the request is still open, its decision becomes a suggestion that waits for the person.
pub async fn unsent(session: &str, ask: &str) {
    let reopened = db::transaction(async |_| {
        let held = session_updates::locked(session).await?;
        if session_state::pending_ask_id(&held.pending_ask).as_deref() != Some(ask) {
            return Ok(());
        }
        let acted = (about(session, ask).await?)
            .filter(|decision| decision.level == Level::Act && decision.answer.is_none());
        let Some(mut decision) = acted else {
            return Ok(());
        };
        update!(decision {
            level: Level::Suggest,
            asked: Some(Ask::Suggest),
            open: true,
        })
        .await?;
        event_log::append("decision.made", &decision.id, decision.to_api()).await?;
        Ok(())
    });
    let reopened: laravel::Result<()> = reopened.await;
    if let Err(error) = reopened {
        tracing::warn!(session, %error, "couldn't put an unsent answer back to the person");
    }
}

/// The request the open `decision` is about, and its option for the answer `chosen`, when the
/// person's answer can go out now: the request is still the open one, the agent offers that
/// answer, and its machine is connected. Checked before the answer is recorded, so the record
/// never says what the session wasn't told.
pub async fn sendable(decision: &Decision, chosen: &str) -> laravel::Result<()> {
    if !(decision.open && decision.asked.is_some_and(Ask::holds)) {
        return Ok(());
    }
    let gone = || problem(409, "That request isn't open any more.");
    let subject = decision.subject.as_deref().ok_or_else(gone)?;
    let session = Session::find(subject).await?.ok_or_else(gone)?;
    let open = session_state::pending_ask_id(&session.pending_ask);
    if open.is_none_or(|open| decision.facts["ask"] != open.as_str()) {
        return Err(gone());
    }
    option_for(&session, decision, chosen)
        .ok_or_else(|| problem(422, "The agent doesn't offer that answer to this request."))?;
    match laravel::resolve::<Hub>().await?.online(&session.runner_id) {
        true => Ok(()),
        false => Err(problem(503, "That machine isn't connected.")),
    }
}

/// The session's open request and its option that says `chosen`, when `decision` is about it.
fn option_for(session: &Session, decision: &Decision, chosen: &str) -> Option<(String, String)> {
    let kind = if chosen == ALLOW {
        "allow_once"
    } else {
        "reject_once"
    };
    let ask = session_state::pending(&session.pending_ask)
        .filter(|ask| decision.facts["ask"] == ask.ask_id.as_str())?;
    let option = ask.options.iter().find(|option| option.kind == kind)?;
    Some((ask.ask_id.clone(), option.option_id.clone()))
}

/// The person answered the decision about a request in Decisions: a request that waited for
/// that answer gets it. One Core had answered already is only checked: what happened stays.
pub async fn confirmed(decision: &Decision) {
    let sent = async {
        let (Some(subject), Some(chosen)) = (&decision.subject, &decision.answer) else {
            return Ok(());
        };
        if !decision.asked.is_some_and(Ask::holds) {
            return Ok(());
        }
        let Some(session) = Session::find(subject).await? else {
            return Ok(());
        };
        if let Some((ask_id, option_id)) = option_for(&session, decision, chosen) {
            crate::session_actions::reply(session, ask_id, option_id, None).await?;
        }
        refused_too_often(subject).await
    };
    let sent: laravel::Result<()> = sent.await;
    if let Err(error) = sent {
        tracing::warn!(decision = decision.id, %error, "couldn't answer a request from its decision");
    }
}

/// Stops answering `session` once the person refused its last requests in a row, as many as they
/// set, or [`REFUSALS`] in all.
async fn refused_too_often(session: &str) -> laravel::Result<()> {
    let answered = Decision::query()
        .filter(
            Decision::kind.eq(KIND.id)
                & Decision::subject.eq(session)
                & Decision::answer.is_not_null(),
        )
        .order_by(Decision::answered_at.desc())
        .get()
        .await?;
    let answers: Vec<String> = (answered.into_iter())
        .filter_map(|decision| decision.answer)
        .collect();
    let in_a_row = usize::try_from(away::read().await.stop).unwrap_or(usize::MAX);
    let refused = |answer: &String| answer == WAIT;
    let run = answers.len() >= in_a_row && answers.iter().take(in_a_row).all(refused);
    if run || answers.iter().filter(|answer| refused(answer)).count() >= REFUSALS {
        stop(session, REFUSED).await?;
    }
    Ok(())
}

/// The request is for something outside the session's folder: its machine answers a look inside
/// by itself, so a read or a search that asks is one elsewhere, and a fetch is the network. So is
/// a tool this code doesn't know that is given an address or something to search for.
pub fn takes_in(ask: &api::Ask) -> bool {
    matches!(ask.tool_call["kind"].as_str(), Some("read" | "search")) || brings_in(&ask.tool_call)
}

/// Whether a step the agent reports brings in text from outside the session's folder: its own
/// fetch, or a tool this code doesn't know that is given an address or something to search for
/// (a web search some agents report as `other`, an MCP tool).
// ponytail: read from the step's kind and input. A command can bring text in too; it is never
// answered for the person, but an edit after it may be. A step that names no kind counts as
// unknown, so an update that only repeats a local search's `query` stops the answers too; look
// its first row up if that turns out to cost sessions.
pub fn brings_in(step: &serde_json::Value) -> bool {
    match step["kind"].as_str() {
        Some("fetch") => true,
        Some("read" | "edit" | "delete" | "move" | "search" | "execute" | "think") => false,
        _ => {
            let input = &step["rawInput"];
            step["toolCallId"].is_string()
                && (input["url"].is_string() || input["query"].is_string())
        }
    }
}

/// `session` took something in from outside its folder: what it does next may be that text's
/// idea, not the person's, so none of its requests is answered for them any more. An error
/// is the caller's to stop on: what lets the text in must not go on without the stop.
pub async fn took_in(session: &str) -> laravel::Result<()> {
    stop(session, OUTSIDE).await
}

/// [`took_in`], for a caller that holds the session's lock: the rows that brought it in and the
/// stop are one write, so a request in the same rows already waits.
pub async fn took_in_here(session: &mut Session) -> laravel::Result<()> {
    stop_here(session, OUTSIDE).await
}

/// From now on every request of `session` waits for the person. The first reason stays.
async fn stop(session: &str, why: &str) -> laravel::Result<()> {
    db::transaction(async |_| {
        let mut session = session_updates::locked(session).await?;
        stop_here(&mut session, why).await
    })
    .await
}

/// [`stop`], with the session's row locked.
async fn stop_here(session: &mut Session, why: &str) -> laravel::Result<()> {
    if session.answers_stopped.is_some() {
        return Ok(());
    }
    update!(session {
        answers_stopped: Some(why.to_owned())
    })
    .await?;
    event_log::append("session.updated", &session.id, session.to_api()).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn facts(tool: Tool) -> Facts {
        Facts {
            ask: "ask-1".into(),
            tool,
            inside: true,
            once: true,
            plans: false,
            project: "prj_1".into(),
            command: None,
            shape: None,
            allowed: 0,
            refused: 0,
            stopped: None,
        }
    }

    fn allows(facts: &Facts) -> bool {
        decide(facts).chosen.as_deref() == Some(ALLOW)
    }

    #[test]
    fn only_a_plain_edit_inside_the_folder_is_allowed() {
        assert!(allows(&facts(Tool::Edit)));
        assert!(!allows(&Facts {
            inside: false,
            ..facts(Tool::Edit)
        }));
        assert!(!allows(&Facts {
            once: false,
            ..facts(Tool::Edit)
        }));
        assert!(!allows(&facts(Tool::Other)));
        // A plan is the person's to approve, and says so even in a session that is stopped.
        let plan = Facts {
            stopped: Some(OUTSIDE.into()),
            ..facts(Tool::Plan)
        };
        assert!(!allows(&plan));
        assert_eq!(
            why_not(&plan).as_deref(),
            Some("A plan is yours to approve")
        );
        // Plan mode: a write asks, wherever the file is.
        assert!(plans(Some("Plan")) && !plans(Some("acceptEdits")) && !plans(None));
        assert!(!allows(&Facts {
            plans: true,
            ..facts(Tool::Edit)
        }));
        for stopped in [REFUSED, OUTSIDE] {
            let stopped = Some(stopped.to_owned());
            assert!(!allows(&Facts {
                stopped,
                ..facts(Tool::Edit)
            }));
        }
        // What isn't allowed waits, and says why.
        let outside = decide(&Facts {
            inside: false,
            ..facts(Tool::Edit)
        });
        assert_eq!(outside.chosen.as_deref(), Some(WAIT));
        let why = outside.candidates[0].rejected.as_deref();
        assert!(why.is_some_and(|why| why.contains("outside")));
    }

    #[test]
    fn a_fetch_or_an_unknown_tool_given_an_address_or_a_search_brings_text_in() {
        let step = |kind: &str, input: serde_json::Value| serde_json::json!({ "sessionUpdate": "tool_call", "toolCallId": "t1", "kind": kind, "rawInput": input });
        let none = serde_json::json!({});
        assert!(brings_in(&step("fetch", none.clone())));
        assert!(brings_in(&step(
            "other",
            serde_json::json!({ "query": "rate limits" })
        )));
        assert!(brings_in(&step(
            "other",
            serde_json::json!({ "url": "https://example.test" })
        )));
        assert!(!brings_in(&step("other", none.clone())));
        assert!(!brings_in(&step(
            "search",
            serde_json::json!({ "query": "fn main" })
        )));
        assert!(!brings_in(&step("edit", none)));
        let talk = serde_json::json!({ "sessionUpdate": "agent_message_chunk", "content": { "query": "x" } });
        assert!(!brings_in(&talk));
    }

    #[test]
    fn a_command_is_picked_only_once_the_person_allowed_it_and_never_refused_it() {
        let command = |allowed, refused| Facts {
            allowed,
            refused,
            ..facts(Tool::Command)
        };
        assert!(!allows(&command(0, 0)));
        assert!(!allows(&command(KNOWN - 1, 0)));
        assert!(allows(&command(KNOWN, 0)));
        assert!(!allows(&command(KNOWN + 5, 1)));
        let twice = decide(&command(2, 0));
        assert_eq!(
            twice.candidates[0].rejected.as_deref(),
            Some("You allowed this command 2 of 3 times")
        );
        // A command with a kind is counted, and named, by it.
        let kind = decide(&Facts {
            shape: Some("gh run view --log".into()),
            ..command(1, 0)
        });
        assert_eq!(
            kind.candidates[0].rejected.as_deref(),
            Some("You allowed `gh run view --log` commands 1 of 3 times")
        );
    }
}
