//! Decisions: the choices Core makes by itself, each made by its kind's rules and written to the
//! decision record with every option's fate. A kind starts in shadow: the code from before still
//! chooses, and the record says whether the rules would have chosen the same. Live, the rules
//! choose. Recording never stops what it records: a failure is logged and the choice stands.

pub mod account;
pub mod machine;

use ainkrad_decide::Ranking;
use ainkrad_protocol::api;
use ainkrad_protocol::ids::DecisionId;
use laravel::db::{self, Json};
use laravel::model::create;
use serde::Serialize;
use serde_json::Value;

use crate::http::errors::problem;
use crate::models::{Decision, Mode};
use crate::{event_log, settings};

/// A kind of decision.
pub struct Kind {
    /// Like `session.machine`; in the record, the API and the kind's settings key.
    pub id: &'static str,
    /// What it decides, for people.
    pub title: &'static str,
    /// The version of its rules. Raise it when they change, so the record says which decided.
    pub rules: i32,
    /// Decides again from recorded facts; `None` when they no longer read.
    again: fn(&Value) -> Option<Ranking>,
}

/// Every kind Core decides.
pub const KINDS: [&Kind; 2] = [&machine::KIND, &account::KIND];

fn mode_key(kind: &str) -> String {
    format!("decisions.{kind}.mode")
}

/// How `kind` runs: shadow until the owner makes it live. A setting that can't be read is shadow.
pub async fn mode(kind: &Kind) -> Mode {
    match settings::get(&mode_key(kind.id)).await {
        Ok(Some(value)) => serde_json::from_value(value).unwrap_or(Mode::Shadow),
        Ok(None) => Mode::Shadow,
        Err(error) => {
            tracing::warn!(kind = kind.id, %error, "couldn't read a decision kind's mode");
            Mode::Shadow
        }
    }
}

/// Every kind with how it runs.
pub async fn kinds() -> Vec<api::DecisionKind> {
    let mut kinds = Vec::with_capacity(KINDS.len());
    for kind in KINDS {
        kinds.push(api::DecisionKind {
            id: kind.id.into(),
            title: kind.title.into(),
            mode: mode(kind).await.into(),
        });
    }
    kinds
}

/// Makes the kind `id` run in `mode`.
pub async fn set_mode(id: &str, mode: Mode) -> laravel::Result<api::DecisionKind> {
    let kind = (KINDS.into_iter().find(|kind| kind.id == id))
        .ok_or_else(|| problem(404, "There is no such kind of decision."))?;
    settings::set(&mode_key(kind.id), serde_json::to_value(mode)?).await?;
    Ok(api::DecisionKind {
        id: kind.id.into(),
        title: kind.title.into(),
        mode: mode.into(),
    })
}

/// What the code from before chose, in shadow.
pub struct Before {
    /// Its choice; `None` when it refused.
    pub chosen: Option<String>,
    /// Its refusal as the person read it, when it gave one.
    pub blocked: Option<String>,
}

impl Before {
    /// From the old code's answer: the id it chose (or none), or its error.
    pub fn of(result: Result<Option<&str>, &laravel::Error>) -> Self {
        match result {
            Ok(id) => Self {
                chosen: id.map(str::to_owned),
                blocked: None,
            },
            Err(error) => Self {
                chosen: None,
                blocked: Some(error.to_string()),
            },
        }
    }

    fn agrees(&self, ranking: &Ranking) -> bool {
        self.chosen == ranking.chosen && (self.blocked.is_none() || self.blocked == ranking.blocked)
    }
}

/// A decision as it was just made.
pub struct Made<'a, F> {
    pub kind: &'a Kind,
    /// What it was made for, like the session's id.
    pub subject: Option<&'a str>,
    pub mode: Mode,
    /// `rules`, or `human` when the person asked for the option.
    pub decider: &'a str,
    /// What the kind's rules were given, enough to decide again.
    pub facts: &'a F,
    pub ranking: &'a Ranking,
    /// In shadow: what the code from before chose.
    pub before: Option<Before>,
}

/// Writes a decision to the record and tells the apps.
pub async fn record<F: Serialize>(made: Made<'_, F>) {
    let agrees = made
        .before
        .as_ref()
        .map(|before| before.agrees(made.ranking));
    if agrees == Some(false) {
        tracing::warn!(
            kind = made.kind.id,
            subject = made.subject,
            "a decision in shadow differs from the code before it"
        );
    }
    let saved = db::transaction(async |_| {
        let decision = create!(Decision {
            id: String::from(DecisionId::generate()),
            kind: made.kind.id,
            subject: made.subject.map(str::to_owned),
            mode: made.mode,
            decider: made.decider,
            rules: made.kind.rules,
            facts: serde_json::to_value(made.facts)?,
            candidates: Json(made.ranking.candidates.clone()),
            chosen: made.ranking.chosen.clone(),
            blocked: made.ranking.blocked.clone(),
            expected: made
                .before
                .as_ref()
                .and_then(|before| before.chosen.clone()),
            agrees,
        })
        .await?;
        event_log::append("decision.made", &decision.id, decision.to_api()).await
    })
    .await;
    if let Err(error) = saved {
        tracing::error!(kind = made.kind.id, %error, "couldn't record a decision");
    }
}

/// The newest decisions first, of one kind or all.
pub async fn list(kind: Option<&str>, limit: u32) -> laravel::Result<Vec<Decision>> {
    let mut query = Decision::query();
    if let Some(kind) = kind {
        query = query.filter(Decision::kind.eq(kind));
    }
    query
        .order_by(Decision::id.desc())
        .limit(u64::from(limit))
        .get()
        .await
}

/// What deciding the record again with today's rules gives.
pub struct Replay {
    /// How many recorded decisions were decided again.
    pub decided: usize,
    /// The ids of those whose choice would differ now, or whose facts no longer read.
    pub differ: Vec<String>,
}

/// Decides every recorded decision of `kind` again from its facts, with the rules as they are now.
pub async fn replay(kind: &Kind) -> laravel::Result<Replay> {
    let recorded = Decision::query()
        .filter(Decision::kind.eq(kind.id))
        .order_by(Decision::id)
        .get()
        .await?;
    let differ = (recorded.iter())
        .filter(|decision| {
            (kind.again)(&decision.facts).is_none_or(|now| {
                (now.chosen, now.blocked) != (decision.chosen.clone(), decision.blocked.clone())
            })
        })
        .map(|decision| decision.id.clone())
        .collect();
    Ok(Replay {
        decided: recorded.len(),
        differ,
    })
}
