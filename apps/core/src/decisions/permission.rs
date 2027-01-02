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
mod stops;

use stops::{OUTSIDE, refused_too_often};
pub use stops::{brings_in, takes_in, took_in, took_in_here, took_outside_text};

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

/// What a rule for `ask`'s command covers, when the person can always allow it
/// ([`crate::permission_rules`]): one plain command, word for word ([`shape::rule`]), that its
/// machine says runs inside the session's folder.
pub fn kind(ask: &api::Ask) -> Option<String> {
    let call = &ask.tool_call;
    let command = (call["rawInput"]["command"].as_str()).filter(|_| call["kind"] == "execute")?;
    shape::rule(command).filter(|_| ask.runs_inside)
}

/// Whether `kind` reads as what a rule may cover: one plain command. A rule answers only a
/// command whose own words ([`kind`]) are the rule's, so one that no command gives answers
/// nothing.
pub fn is_kind(kind: &str) -> bool {
    shape::rule(kind).is_some()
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

#[cfg(test)]
mod tests;
