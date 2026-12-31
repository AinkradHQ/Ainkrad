//! Which model an AI Session gets when the person leaves it on Auto: the strongest one its agent
//! offers, unless the task reads as a small one of a kind that has gone well on a faster model.
//! A session on Auto whose steps keep failing moves to a stronger one.

use ainkrad_decide::{Choice, Ranking, Rules};
use ainkrad_protocol::api;
use ainkrad_protocol::link::Down;
use laravel::db;
use laravel::model::update;
use serde::{Deserialize, Serialize};

use super::{Before, Kind, Made, trust};
use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::{Device, Level, Session, State};
use crate::session_updates;

/// The kind.
pub const KIND: Kind = Kind {
    id: "session.model",
    title: "Which model an AI Session gets on Auto",
    rules: 1,
    first: Level::Watch,
    shown: false,
    asks: None,
    again: |facts| Some(decide(&serde_json::from_value(facts.clone()).ok()?)),
};

/// Sessions of one kind of task in a row that ran on a faster model and stayed on it, before
/// Auto gives that kind a faster model too.
const PROVEN: u32 = 5;
/// Failed steps in a row that mean a session is stuck.
const STUCK: usize = 3;

// ponytail: a model's strength is read from its name, not measured. An agent whose names say
// nothing keeps its own order, so Auto gives its default.
const FAST: [&str; 8] = [
    "haiku", "mini", "flash", "nano", "lite", "small", "fast", "low",
];
const STRONG: [&str; 6] = ["opus", "pro", "max", "ultra", "large", "high"];

// ponytail: a few cue words on a short prompt. Anything else is no kind of task, and gets the
// strongest model.
const SHAPES: [(&str, &[&str]); 5] = [
    ("rename", &["rename"]),
    ("typo", &["typo", "spelling"]),
    ("docs", &["readme", "changelog", "docs", "comment"]),
    ("bump", &["bump"]),
    ("format", &["format", "lint"]),
];
/// The longest prompt that can read as a small task.
const SHORT: usize = 240;

/// How strong a model is among its agent's.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Tier {
    Fast,
    Balanced,
    Strong,
}

/// What the decision is given.
#[derive(Debug, Serialize, Deserialize)]
pub struct Facts {
    /// The agent the session runs.
    pub agent: String,
    /// The models it offers on the session's machine, its own default first.
    pub models: Vec<Offered>,
    /// The kind of small task the prompt reads as.
    pub shape: Option<String>,
    /// How many sessions of that kind ran on a faster model and stayed on it.
    pub proven: u32,
    /// The model the session got stuck on.
    pub stuck_on: Option<String>,
}

/// One model as the decision sees it.
#[derive(Debug, Serialize, Deserialize)]
pub struct Offered {
    pub id: String,
    pub name: String,
    pub tier: Tier,
    /// Its place in the agent's own order, from 0.
    pub place: i64,
}

impl Choice for Offered {
    fn id(&self) -> &str {
        &self.id
    }
    fn label(&self) -> &str {
        &self.name
    }
}

fn tier(model: &api::Choice) -> Tier {
    let text = format!("{} {}", model.id, model.name).to_lowercase();
    let says = |cues: &[&str]| {
        text.split(|c: char| !c.is_ascii_alphanumeric())
            .any(|word| cues.contains(&word))
    };
    if says(&FAST) {
        Tier::Fast
    } else if says(&STRONG) {
        Tier::Strong
    } else {
        Tier::Balanced
    }
}

/// The kind of small task `prompt` reads as, if any.
fn shape(prompt: &str) -> Option<&'static str> {
    if prompt.chars().count() > SHORT {
        return None;
    }
    // Whole words that start with a cue: "formatting" is one, "information" isn't.
    let text = prompt.to_lowercase();
    let words: Vec<&str> = text.split(|c: char| !c.is_alphanumeric()).collect();
    let said = |cue: &&str| words.iter().any(|word| word.starts_with(cue));
    (SHAPES.iter())
        .find(|(_, cues)| cues.iter().any(said))
        .map(|(shape, _)| *shape)
}

/// Decides. Nothing chosen: a stuck session is already on the strongest model there is.
pub fn decide(facts: &Facts) -> Ranking {
    let stuck = (facts.stuck_on.as_ref())
        .and_then(|id| facts.models.iter().find(|model| &model.id == id))
        .map(|model| model.tier);
    let small = facts.shape.is_some() && facts.proven >= PROVEN;
    Rules::new()
        .filter("No model is stronger.", move |model: &Offered| {
            stuck
                .filter(|stuck| model.tier <= *stuck)
                .map(|_| "Not stronger than the one it got stuck on".to_owned())
        })
        // A small task of a proven kind: the middle one, never the fastest.
        .score("fit", move |model| match (small, model.tier) {
            (true, Tier::Balanced) => 3,
            (_, Tier::Strong) => 2,
            (_, Tier::Balanced) => 1,
            (_, Tier::Fast) => 0,
        })
        .score("agent_order", |model| -model.place)
        .rank(&facts.models)
}

async fn facts(
    agent: &str,
    offered: &[api::Choice],
    prompt: &str,
    stuck_on: Option<&str>,
) -> laravel::Result<Facts> {
    let models: Vec<Offered> = (offered.iter().zip(0..))
        .map(|(model, place)| Offered {
            id: model.id.clone(),
            name: model.name.clone(),
            tier: tier(model),
            place,
        })
        .collect();
    let shape = shape(prompt);
    let proven = match shape {
        Some(shape) => proven(agent, shape).await?,
        None => 0,
    };
    Ok(Facts {
        agent: agent.to_owned(),
        models,
        shape: shape.map(str::to_owned),
        proven,
        stuck_on: stuck_on.map(str::to_owned),
    })
}

/// Sessions of this kind of task that started below the agent's strongest tier, are still on
/// that model and finished a turn the agent ended by itself, since the last one of the kind
/// that got stuck: a pick the person
/// changed doesn't count, and one stuck session means the kind has to prove itself again.
async fn proven(agent: &str, shape: &str) -> laravel::Result<u32> {
    #[derive(db::FromRow)]
    struct Row {
        chosen: String,
        facts: serde_json::Value,
    }
    let kind = KIND.id;
    let rows = db::query!(
        "SELECT chosen, facts FROM decisions
         WHERE kind = {kind} AND NOT open AND chosen IS NOT NULL AND correct IS DISTINCT FROM false
           AND facts->>'agent' = {agent} AND facts->>'shape' = {shape} AND facts->>'stuck_on' IS NULL
           AND EXISTS (SELECT 1 FROM sessions s WHERE s.id = decisions.subject AND s.model = decisions.chosen)
           AND EXISTS (SELECT 1 FROM session_updates u
                       WHERE u.session_id = decisions.subject AND u.kind = 'turn_end'
                         AND u.data->>'stop_reason' = 'end_turn' AND u.data->>'error' IS NULL)
           AND created_at > coalesce((SELECT max(created_at) FROM decisions
                                      WHERE kind = {kind} AND facts->>'agent' = {agent}
                                        AND facts->>'shape' = {shape}
                                        AND facts->>'stuck_on' IS NOT NULL), '-infinity')
         ORDER BY created_at DESC LIMIT 50"
    )
    .select_as::<Row>()
    .await?;
    let stayed = rows.into_iter().filter(|row| {
        serde_json::from_value::<Facts>(row.facts.clone()).is_ok_and(|facts| {
            (facts.models.iter()).any(|model| model.id == row.chosen && model.tier < Tier::Strong)
        })
    });
    Ok(u32::try_from(stayed.count()).unwrap_or(u32::MAX))
}

/// The model a new session on Auto starts with, recorded, and whether the choice waits for the
/// person's answer. `None`: the agent's own default, as before Auto, or it names no models.
pub async fn pick(
    agent: &str,
    offered: &[api::Choice],
    prompt: &str,
    session: &str,
) -> laravel::Result<(Option<String>, bool)> {
    if offered.is_empty() {
        return Ok((None, false));
    }
    let facts = facts(agent, offered, prompt, None).await?;
    let ranking = decide(&facts);
    let level = trust::level(&KIND).await;
    let waits = super::record(Made {
        kind: &KIND,
        subject: Some(session),
        level,
        decider: "rules",
        pick: ranking.chosen.clone(),
        can_wait: true,
        facts: &facts,
        ranking: &ranking,
        before: (level == Level::Watch)
            .then(|| Before::of(Ok(offered.first().map(|model| model.id.as_str())))),
    })
    .await;
    let chosen = ranking.chosen.filter(|_| level != Level::Watch);
    Ok((chosen, waits))
}

/// Records that the person asked for `model` for `session`, beside what the rules would have
/// picked. Not a check of the rules: it may be a default, sent with every session.
pub async fn asked_for(
    agent: &str,
    offered: &[api::Choice],
    prompt: &str,
    model: &str,
    session: &str,
) {
    if !offered.iter().any(|offered| offered.id == model) {
        return;
    }
    let facts = match facts(agent, offered, prompt, None).await {
        Ok(facts) => facts,
        Err(error) => {
            tracing::error!(%error, "couldn't read what a person chose a model among");
            return;
        }
    };
    let own = decide(&facts);
    let ranking = Ranking {
        chosen: Some(model.to_owned()),
        blocked: None,
        candidates: own.candidates,
    };
    super::record(Made {
        kind: &KIND,
        subject: Some(session),
        level: trust::level(&KIND).await,
        decider: "human",
        pick: own.chosen,
        can_wait: false,
        facts: &facts,
        ranking: &ranking,
        before: None,
    })
    .await;
}

/// After a step of `session` failed: one whose last steps all failed is recorded as stuck on
/// its model, and moves to a stronger one when Auto chose its model and the kind acts.
/// Errors are logged: the session goes on as it is.
pub async fn after_failure(session: &Session) {
    if let Err(error) = unstick(session).await {
        tracing::warn!(session = %session.id, %error, "couldn't move a stuck session to a stronger model");
    }
}

async fn unstick(session: &Session) -> laravel::Result<()> {
    let hub = laravel::resolve::<Hub>().await?;
    db::transaction(async |_| {
        // The session as it is now, and held: since these rows came in the person may have set
        // its model or ended it, and another run of failures may already have moved it.
        let session = session_updates::locked(&session.id).await?;
        if !matches!(session.state, State::Working | State::Asking) || !stuck(&session.id).await? {
            return Ok(());
        }
        let Some(machine) = Device::find(&session.runner_id).await? else {
            return Ok(());
        };
        let offered = (machine.to_runner(true).agents.into_iter())
            .find(|agent| agent.id == session.agent)
            .map(|agent| agent.models)
            .unwrap_or_default();
        let Some(on) =
            (session.model.clone()).or_else(|| offered.first().map(|model| model.id.clone()))
        else {
            return Ok(());
        };
        let facts = facts(&session.agent, &offered, &session.prompt, Some(&on)).await?;
        let ranking = decide(&facts);
        // Already on the strongest, or already moved off this one: nothing new to say.
        let Some(to) = ranking.chosen.clone() else {
            return Ok(());
        };
        let level = trust::level(&KIND).await;
        let made = Made {
            kind: &KIND,
            subject: Some(&session.id),
            level,
            decider: "rules",
            pick: Some(to.clone()),
            can_wait: false,
            facts: &facts,
            ranking: &ranking,
            before: (level == Level::Watch).then(|| Before::of(Ok(Some(on.as_str())))),
        };
        // A model the person chose stays, whatever the kind may do. That it got stuck is
        // recorded as their choice beside the rules' pick: its kind of task didn't go well there.
        if session.model_pinned {
            let stays = Ranking {
                chosen: Some(on.clone()),
                blocked: None,
                candidates: ranking.candidates.clone(),
            };
            super::record(Made {
                decider: "human",
                ranking: &stays,
                before: None,
                ..made
            })
            .await;
            return Ok(());
        }
        // Nothing is recorded for a move that can't be sent: the next failed step tries again.
        if level == Level::Act && !hub.online(&session.runner_id) {
            return Ok(());
        }
        super::record(made).await;
        if level == Level::Act {
            let name = |id: &str| {
                (offered.iter().find(|model| model.id == id))
                    .map_or_else(|| id.to_owned(), |model| model.name.clone())
            };
            let note = format!(
                "Moved to {}: its last {STUCK} steps failed on {}.",
                name(&to),
                name(&on)
            );
            set(&hub, session, to, note).await?;
        }
        Ok(())
    })
    .await
}

/// Whether the session's last [`STUCK`] finished steps all failed, and it was not already
/// moved for them.
async fn stuck(session: &str) -> laravel::Result<bool> {
    #[derive(db::FromRow)]
    struct Step {
        call: Option<String>,
        failed: bool,
    }
    let kind = KIND.id;
    // Steps since the last time it was found stuck: one run of failures moves it once.
    let steps = db::query!(
        "SELECT data->>'toolCallId' AS call, data->>'status' = 'failed' AS failed FROM session_updates
         WHERE session_id = {session} AND kind = 'acp'
           AND data->>'sessionUpdate' = 'tool_call_update' AND data->>'status' IN ('completed', 'failed')
           AND received_at > coalesce((SELECT max(created_at) FROM decisions
                                       WHERE kind = {kind} AND subject = {session}
                                         AND facts->>'stuck_on' IS NOT NULL), '-infinity')
         ORDER BY seq DESC LIMIT 12"
    )
    .select_as::<Step>()
    .await?;
    // A step counts once, by how it ended last: one that reports its failure again isn't three.
    let mut seen = Vec::new();
    let last: Vec<bool> = (steps.into_iter())
        .filter(|step| match &step.call {
            Some(call) if seen.contains(call) => false,
            Some(call) => {
                seen.push(call.clone());
                true
            }
            None => true,
        })
        .map(|step| step.failed)
        .take(STUCK)
        .collect();
    Ok(last.len() == STUCK && last.iter().all(|failed| *failed))
}

/// Gives a running session the model `to`: its agent switches from its next step.
async fn set(hub: &Hub, mut session: Session, to: String, note: String) -> laravel::Result<()> {
    // ponytail: agents that take their model as the `model` setting; one that only takes ACP
    // `session/set_model` ignores this and stays where it is.
    let frame = Down::SessionConfig {
        session_id: session.id.clone().into(),
        config_id: "model".to_owned(),
        value: to.clone(),
        note: Some(note),
    };
    // The caller holds the session, and its machine's link may be waiting for it: only if the queue
    // has room. Else the error undoes the decision recorded, and the next failed step tries again.
    if !hub.try_send(&session.runner_id, frame) {
        return Err(problem(503, "That machine isn't connected."));
    }
    // Kept: the session is on the stronger model now.
    update!(session { model: Some(to) }).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn facts(names: &[&str], shape: Option<&str>, proven: u32, stuck_on: Option<&str>) -> Facts {
        let models = (names.iter().zip(0..))
            .map(|(name, place)| Offered {
                id: (*name).into(),
                name: (*name).into(),
                tier: tier(&api::Choice {
                    id: (*name).into(),
                    name: (*name).into(),
                }),
                place,
            })
            .collect();
        Facts {
            agent: "claude".into(),
            models,
            shape: shape.map(str::to_owned),
            proven,
            stuck_on: stuck_on.map(str::to_owned),
        }
    }

    #[test]
    fn the_strongest_model_is_chosen_unless_the_task_is_a_proven_small_one() {
        let names = [
            "default",
            "claude-opus-5",
            "claude-sonnet-5",
            "claude-haiku-5",
        ];
        let chosen = |shape, proven| decide(&facts(&names, shape, proven, None)).chosen;
        assert_eq!(chosen(None, 0).as_deref(), Some("claude-opus-5"));
        // A kind of task counts only once it went well on a faster model often enough.
        assert_eq!(
            chosen(Some("rename"), PROVEN - 1).as_deref(),
            Some("claude-opus-5")
        );
        // Then the middle one: the agent's first of that strength, never the fastest.
        assert_eq!(chosen(Some("rename"), PROVEN).as_deref(), Some("default"));
    }

    #[test]
    fn names_that_say_nothing_keep_the_agents_own_default() {
        let ranking = decide(&facts(&["gpt-5.2-codex", "gpt-5.2"], None, 0, None));
        assert_eq!(ranking.chosen.as_deref(), Some("gpt-5.2-codex"));
    }

    #[test]
    fn a_stuck_session_moves_only_to_a_stronger_model() {
        let names = ["gemini-flash", "gemini-pro"];
        let moved = decide(&facts(&names, None, 0, Some("gemini-flash")));
        assert_eq!(moved.chosen.as_deref(), Some("gemini-pro"));
        let top = decide(&facts(&names, None, 0, Some("gemini-pro")));
        assert_eq!(
            (top.chosen, top.blocked.as_deref()),
            (None, Some("No model is stronger."))
        );
    }

    #[test]
    fn only_a_short_prompt_with_a_cue_reads_as_a_small_task() {
        assert_eq!(shape("Rename the events table to activity"), Some("rename"));
        assert_eq!(shape("Fix the typo in the README"), Some("typo"));
        assert_eq!(shape("Why does the importer drop rows on a retry?"), None);
        assert_eq!(
            shape(&format!("rename it. {}", "and more ".repeat(40))),
            None
        );
    }
}
