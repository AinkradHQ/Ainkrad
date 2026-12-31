//! How far each kind of decision is trusted: the level the person set, what its checked
//! decisions say, and the one switch that pauses acting everywhere. A kind may act only on
//! evidence, and Core takes it back to suggesting when the evidence no longer holds.

use ainkrad_decide::trust::at_least;
use ainkrad_protocol::api;
use laravel::db;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

use super::{KINDS, Kind, model};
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
    /// Only the checks from then on count: the kind decides another way since ([`restart`]).
    #[serde(default)]
    since: Option<Timestamp>,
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
    if trust.level == Level::Act && !evidence(kind, trust.since).await?.ready {
        take_back(kind, &mut trust, "A check showed it wrong too often.").await;
        return Ok(());
    }
    let shown = describe(kind, &trust).await?;
    event_log::append("decision_kind.changed", kind.id, shown).await?;
    Ok(())
}

/// Tells the apps how `kind` stands now.
pub async fn announce(kind: &Kind) -> laravel::Result<()> {
    let shown = describe(kind, &current(kind).await).await?;
    event_log::append("decision_kind.changed", kind.id, shown).await?;
    Ok(())
}

/// The kind decides another way from now on (its model changed): its checks start over, and
/// one that acts goes back to suggesting, with `why`.
pub async fn restart(kind: &Kind, why: &str) -> laravel::Result<()> {
    let mut trust = current(kind).await;
    trust.since = Some(laravel::now().timestamp());
    if trust.level == Level::Act {
        take_back(kind, &mut trust, why).await;
        return Ok(());
    }
    store(kind, &trust).await.map(drop)
}

/// What the checked decisions of `kind` say, under its rules as they are now and, when it
/// started over, `since` then.
pub async fn evidence(
    kind: &Kind,
    since: Option<Timestamp>,
) -> laravel::Result<api::DecisionEvidence> {
    // ponytail: reads every checked row of the kind; count in SQL when a kind has thousands.
    let rows = db::table("decisions").filter(
        db::col("kind").eq(kind.id)
            & db::col("rules").eq(kind.rules)
            & db::col("correct").is_not_null(),
    );
    let rows = match since {
        Some(since) => rows.filter(db::col("created_at").gt(since)),
        None => rows,
    };
    let checks: Vec<(Option<String>, bool)> = rows.select(["asked", "correct"]).get().await?;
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
        ready: checked >= NEEDED && bound >= TARGET,
    })
}

async fn describe(kind: &Kind, trust: &Trust) -> laravel::Result<api::DecisionKind> {
    Ok(api::DecisionKind {
        id: kind.id.into(),
        title: kind.title.into(),
        level: trust.level.into(),
        evidence: evidence(kind, trust.since).await?,
        spot_in: SPOT_IN,
        back: trust.back.clone(),
        model: model::describe(kind).await?,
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

/// One kind with how far it is trusted.
pub async fn kind(kind: &Kind) -> laravel::Result<api::DecisionKind> {
    describe(kind, &current(kind).await).await
}

/// Sets the level of `kind`. Acting needs the evidence for it.
pub async fn set_level(kind: &Kind, level: Level) -> laravel::Result<api::DecisionKind> {
    let since = stored(kind).await.since;
    if level == Level::Act && !evidence(kind, since).await?.ready {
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
        since,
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
pub async fn set_paused(paused: bool) -> laravel::Result<()> {
    settings::set(PAUSED, paused.into()).await
}
