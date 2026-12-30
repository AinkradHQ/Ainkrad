//! How far each kind of decision is trusted: the level the person set, what its checked
//! decisions say, and the one switch that pauses acting everywhere. A kind may act only on
//! evidence, and Core takes it back to suggesting when the evidence no longer holds.

use ainkrad_decide::trust::at_least;
use ainkrad_protocol::api;
use laravel::db;
use serde::{Deserialize, Serialize};

use super::{KINDS, Kind};
use crate::http::errors::problem;
use crate::models::Level;
use crate::{event_log, settings};

/// The checked decisions a kind needs before it may act: the least that can show [`TARGET`].
pub const NEEDED: u32 = 59;
/// The percent right a kind must be counted on for before it may act.
pub const TARGET: u8 = 95;
/// While a kind acts, one decision in this many still goes to the person.
pub const SPOT_IN: u32 = 10;
/// While a kind suggests, one question in this many hides the pick, so the answer is checked.
pub const BLIND_IN: u32 = 2;

const PAUSED: &str = "decisions.paused";

/// A kind's trust as it is kept in settings.
#[derive(Default, Serialize, Deserialize)]
struct Trust {
    level: Level,
    /// The version of the kind's rules the level was set for.
    rules: i32,
    back: Option<api::DecisionBack>,
}

fn key(kind: &Kind) -> String {
    format!("decisions.{}.trust", kind.id)
}

/// A setting that was never made, or can't be read, is the kind's first level.
async fn stored(kind: &Kind) -> Trust {
    let first = || Trust {
        level: kind.first,
        ..Trust::default()
    };
    match settings::get(&key(kind)).await {
        Ok(Some(value)) => serde_json::from_value(value).unwrap_or_else(|_| first()),
        Ok(None) => first(),
        Err(error) => {
            tracing::warn!(kind = kind.id, %error, "couldn't read a decision kind's trust");
            first()
        }
    }
}

async fn store(kind: &Kind, trust: &Trust) -> laravel::Result<api::DecisionKind> {
    settings::set(&key(kind), serde_json::to_value(trust)?).await?;
    let shown = describe(kind, trust).await?;
    event_log::append("decision_kind.changed", kind.id, &shown).await?;
    Ok(shown)
}

/// The level `kind` runs at now: the one the person set, but acting only while its rules are
/// the ones it was trusted with and autonomy isn't paused.
pub async fn level(kind: &Kind) -> Level {
    let trust = current(kind).await;
    if trust.level == Level::Act && paused().await {
        Level::Suggest
    } else {
        trust.level
    }
}

/// What is stored for `kind`, after taking it back from acting if its rules are no longer the
/// ones it was trusted with.
async fn current(kind: &Kind) -> Trust {
    let mut trust = stored(kind).await;
    if trust.level == Level::Act && trust.rules != kind.rules {
        take_back(kind, &mut trust, "Its rules changed.").await;
    }
    trust
}

/// Moves an acting kind back to suggesting, and keeps why for the person.
async fn take_back(kind: &Kind, trust: &mut Trust, why: &str) {
    trust.level = Level::Suggest;
    trust.rules = kind.rules;
    trust.back = Some(api::DecisionBack {
        at: laravel::now().timestamp(),
        why: why.into(),
    });
    if let Err(error) = store(kind, trust).await {
        tracing::error!(kind = kind.id, %error, "couldn't take a decision kind back from acting");
    }
}

/// After a decision of `kind` was checked: an acting kind whose evidence no longer holds goes
/// back to suggesting, and the apps hear the kind's new evidence either way.
pub async fn review(kind: &Kind) -> laravel::Result<()> {
    let mut trust = current(kind).await;
    if trust.level == Level::Act && !evidence(kind).await?.ready {
        take_back(kind, &mut trust, "A check showed it wrong too often.").await;
        return Ok(());
    }
    let shown = describe(kind, &trust).await?;
    event_log::append("decision_kind.changed", kind.id, shown).await?;
    Ok(())
}

/// What the checked decisions of `kind` say, under its rules as they are now.
pub async fn evidence(kind: &Kind) -> laravel::Result<api::DecisionEvidence> {
    // ponytail: reads every checked row of the kind; count in SQL when a kind has thousands.
    let checks: Vec<(Option<String>, bool)> = db::table("decisions")
        .filter(
            db::col("kind").eq(kind.id)
                & db::col("rules").eq(kind.rules)
                & db::col("correct").is_not_null(),
        )
        .select(["asked", "correct"])
        .get()
        .await?;
    let (mut right, mut blind, mut spot) = (0, 0, 0);
    for (asked, correct) in &checks {
        right += u32::from(*correct);
        match asked.as_deref() {
            Some("blind") => blind += 1,
            Some("spot") => spot += 1,
            // A suggestion the person changed, or one whose pick they judged.
            _ => {}
        }
    }
    let checked = u32::try_from(checks.len()).unwrap_or(u32::MAX);
    // Rounded down: the percent is a promise, so it never claims more than the bound.
    let bound = (at_least(right.into(), checked.into()) * 100.0).floor() as u8;
    Ok(api::DecisionEvidence {
        checked,
        right,
        at_least: bound,
        blind,
        spot,
        needed: NEEDED,
        target: TARGET,
        ready: kind.alone && checked >= NEEDED && bound >= TARGET,
    })
}

async fn describe(kind: &Kind, trust: &Trust) -> laravel::Result<api::DecisionKind> {
    Ok(api::DecisionKind {
        id: kind.id.into(),
        title: kind.title.into(),
        level: trust.level.into(),
        evidence: evidence(kind).await?,
        spot_in: SPOT_IN,
        back: trust.back.clone(),
    })
}

/// Every kind with how far it is trusted.
pub async fn kinds() -> laravel::Result<Vec<api::DecisionKind>> {
    let mut kinds = Vec::with_capacity(KINDS.len());
    for kind in KINDS {
        kinds.push(describe(kind, &current(kind).await).await?);
    }
    Ok(kinds)
}

/// Sets the level of the kind `id`. Acting needs the evidence for it.
pub async fn set_level(id: &str, level: Level) -> laravel::Result<api::DecisionKind> {
    let kind = (KINDS.into_iter().find(|kind| kind.id == id))
        .ok_or_else(|| problem(404, "There is no such kind of decision."))?;
    if level == Level::Act && !kind.alone {
        return Err(problem(422, "It always asks you for now."));
    }
    if level == Level::Act && !evidence(kind).await?.ready {
        return Err(problem(
            422,
            format!(
                "It needs {NEEDED} checked decisions and at least {TARGET}% right before it can act."
            ),
        ));
    }
    let trust = Trust {
        level,
        rules: kind.rules,
        back: None,
    };
    store(kind, &trust).await
}

/// Whether acting is paused everywhere. A setting that can't be read is paused.
pub async fn paused() -> bool {
    match settings::get(PAUSED).await {
        Ok(value) => value.and_then(|value| value.as_bool()).unwrap_or(false),
        Err(error) => {
            tracing::warn!(%error, "couldn't read whether autonomy is paused");
            true
        }
    }
}

/// Pauses acting everywhere, or resumes it. The levels are kept.
pub async fn set_paused(paused: bool) -> laravel::Result<api::Autonomy> {
    settings::set(PAUSED, paused.into()).await?;
    let autonomy = api::Autonomy { paused };
    event_log::append("autonomy.changed", "autonomy", autonomy).await?;
    Ok(autonomy)
}
