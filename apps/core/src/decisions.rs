//! Decisions: the choices Core makes by itself, each made by its kind's rules and written to the
//! decision record with every option's fate. A kind starts at watch: the code from before still
//! chooses, and the record says whether the rules would have chosen the same. At suggest the
//! person is asked; at act the rules choose ([`trust`] says when a kind may). A kind may put its
//! question to a decision model too ([`model`]); the rules still come first. Recording never
//! stops what it records: a failure is logged and the choice stands.

pub mod account;
pub mod away;
pub mod deciders;
pub mod keep;
pub mod machine;
pub mod model;
pub mod permission;
pub mod session_model;
pub mod trust;

use ainkrad_decide::Ranking;
use ainkrad_protocol::ids::DecisionId;
use laravel::db::{self, Json};
use laravel::lottery::Lottery;
use laravel::model::{create, update};
use laravel::prelude::ToSpan;
use serde::Serialize;
use serde_json::Value;

use crate::event_log;
use crate::http::errors::problem;
use crate::models::{Ask, Decision, Level};

/// A kind of decision.
pub struct Kind {
    /// Like `session.machine`; in the record, the API and the kind's settings key.
    pub id: &'static str,
    /// What it decides, for people.
    pub title: &'static str,
    /// The version of its rules. Raise it when they change, so the record says which decided.
    pub rules: i32,
    /// The level it has until the person sets one. A kind that replaces older code starts at
    /// watch; one with nothing before it has nothing to watch.
    pub first: Level,
    /// Asking is showing its pick, like a sentence to keep: the pick is never hidden, and every
    /// answer checks it, because the person judges the pick itself.
    pub shown: bool,
    /// What a decision model can be asked for it; `None`: its rules always decide alone.
    pub asks: Option<&'static model::Asks>,
    /// Decides again from recorded facts; `None` when they no longer read.
    again: fn(&Value) -> Option<Ranking>,
}

/// Every kind Core decides.
pub const KINDS: [&Kind; 5] = [
    &machine::KIND,
    &account::KIND,
    &session_model::KIND,
    &permission::KIND,
    &keep::KIND,
];

/// The kind named `id`.
pub fn kind(id: &str) -> Option<&'static Kind> {
    KINDS.into_iter().find(|kind| kind.id == id)
}

/// What the code from before chose, at watch.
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
    pub level: Level,
    /// `rules`, `model` when a decision model's answer was part of it, or `human` when the
    /// person asked for the option.
    pub decider: &'a str,
    /// What the kind's own rules pick: the ranking's choice, unless the person asked for theirs.
    pub pick: Option<String>,
    /// Checked as it is made, and how: the person's own choice already says whether the pick
    /// was right. `None`: only their answer can.
    pub check: Option<bool>,
    /// What it is for hasn't begun and can wait for the person's answer.
    pub can_wait: bool,
    /// What the kind's rules were given, enough to decide again.
    pub facts: &'a F,
    pub ranking: &'a Ranking,
    /// At watch: what the code from before chose.
    pub before: Option<Before>,
}

impl<F> Made<'_, F> {
    /// How it goes to the person, if it does: only a choice the rules made among several.
    fn ask(&self) -> Option<Ask> {
        let options = (self.ranking.candidates.iter())
            .filter(|candidate| candidate.rejected.is_none())
            .count();
        if self.decider == "human" || options < 2 {
            return None;
        }
        match self.level {
            Level::Watch => None,
            Level::Suggest if !self.can_wait => None,
            Level::Suggest if self.kind.shown || self.tied() => Some(Ask::Suggest),
            Level::Suggest if Lottery::odds(1, trust::BLIND_IN).draw() => Some(Ask::Blind),
            Level::Suggest => Some(Ask::Suggest),
            Level::Act => Lottery::odds(1, trust::SPOT_IN).draw().then_some(Ask::Spot),
        }
    }
}

/// Writes a decision to the record and tells the apps. True: it was put to the person, and
/// what it is for waits for their answer ([`answer`]). One that can't be written is logged and
/// doesn't wait: what it is for goes on as the pick says.
pub async fn record<F: Serialize>(made: Made<'_, F>) -> bool {
    let kind = made.kind.id;
    try_record(made).await.unwrap_or_else(|error| {
        tracing::error!(kind, %error, "couldn't record a decision");
        false
    })
}

/// [`record`], for a pick that must not be acted on unless it is on the record.
pub async fn try_record<F: Serialize>(made: Made<'_, F>) -> laravel::Result<bool> {
    let agrees = made
        .before
        .as_ref()
        .map(|before| before.agrees(made.ranking));
    if agrees == Some(false) {
        tracing::warn!(
            kind = made.kind.id,
            subject = made.subject,
            "a decision at watch differs from the code before it"
        );
    }
    let asked = made.ask();
    db::transaction(async |_| {
        let decision = create!(Decision {
            id: String::from(DecisionId::generate()),
            kind: made.kind.id,
            subject: made.subject.map(str::to_owned),
            level: made.level,
            decider: made.decider,
            rules: made.kind.rules,
            facts: serde_json::to_value(made.facts)?,
            candidates: Json(made.ranking.candidates.clone()),
            chosen: made.ranking.chosen.clone(),
            pick: made.pick.clone(),
            blocked: made.ranking.blocked.clone(),
            expected: made
                .before
                .as_ref()
                .and_then(|before| before.chosen.clone()),
            agrees,
            asked,
            open: asked.is_some(),
            correct: made.check,
        })
        .await?;
        event_log::append("decision.made", &decision.id, decision.to_api()).await
    })
    .await?;
    Ok(asked.is_some_and(Ask::holds))
}

impl<F> Made<'_, F> {
    /// Another usable option scores exactly as the chosen one: the pick between them is a coin
    /// toss, so hiding it would check nothing about the kind. Options that aren't scored (allow
    /// or deny) are never a tie.
    fn tied(&self) -> bool {
        let usable = || (self.ranking.candidates.iter()).filter(|option| option.rejected.is_none());
        usable()
            .find(|option| Some(&option.id) == self.ranking.chosen.as_ref())
            .is_some_and(|chosen| {
                !chosen.scores.is_empty()
                    && usable().any(|other| other.id != chosen.id && other.scores == chosen.scores)
            })
    }
}

/// Records the person's answer to an open decision. One they were shown the pick for is
/// checked only when they changed it: agreeing with a pick you can see proves little. Unless
/// the pick is what they judge ([`Kind::shown`]): then every answer checks it. A decision that
/// acted without asking can be answered too, once: the person's own spot check.
pub async fn answer(id: &str, chosen: &str) -> laravel::Result<Decision> {
    db::transaction(async |_| {
        let mut decision = Decision::query()
            .filter(Decision::id.eq(id))
            .lock_for_update()
            .first()
            .await?
            .ok_or_else(|| problem(404, "There is no such decision."))?;
        // Their own check of one that acted without asking. Like any check, only of a decision
        // that had a choice: one with a single usable option proves nothing about its kind.
        let usable = (decision.candidates.0.iter())
            .filter(|candidate| candidate.rejected.is_none())
            .count();
        let own_check = decision.asked.is_none()
            && decision.level == Level::Act
            && decision.decider != "human"
            && decision.answer.is_none()
            && usable > 1;
        let asked = match decision.asked {
            Some(asked) => asked,
            None if own_check => Ask::Spot,
            None => return Err(problem(409, "This decision isn't waiting for an answer.")),
        };
        if !decision.open && !own_check {
            let why = match decision.answer {
                Some(_) => "This decision was answered already.",
                None => "This decision was closed: its AI Session is gone.",
            };
            return Err(problem(409, why));
        }
        if !(decision.candidates.0.iter())
            .any(|candidate| candidate.id == chosen && candidate.rejected.is_none())
        {
            return Err(problem(422, "Pick one of the options that can be used."));
        }
        let same = decision.pick.as_deref() == Some(chosen);
        let judged = kind(&decision.kind).is_some_and(|kind| kind.shown);
        let correct = (judged || asked != Ask::Suggest || !same).then_some(same);
        // A spot check is asked after the fact: what was chosen then stays.
        let happened = match asked.holds() {
            true => Some(chosen.to_owned()),
            false => decision.chosen.clone(),
        };
        update!(decision {
            asked: Some(asked),
            open: false,
            answer: Some(chosen.to_owned()),
            answered_at: Some(laravel::now().timestamp()),
            chosen: happened,
            correct,
        })
        .await?;
        event_log::append("decision.answered", &decision.id, decision.to_api()).await?;
        Ok(decision)
    })
    .await
}

/// After an answer to `decision` is saved for good: its kind's evidence changed. A failure
/// here is logged, because the answer stands either way.
pub async fn checked(decision: &Decision) {
    let Some(kind) = kind(&decision.kind) else {
        return;
    };
    if let Err(error) = trust::review(kind).await {
        tracing::error!(kind = kind.id, %error, "couldn't review a kind after an answer");
    }
}

/// The subjects that wait for the person's answer to a decision.
pub async fn waiting() -> laravel::Result<Vec<String>> {
    let subjects = Decision::query()
        .filter(Decision::open.eq(true) & Decision::asked.ne(Ask::Spot))
        .get()
        .await?;
    Ok((subjects.into_iter())
        .filter_map(|decision| decision.subject)
        .collect())
}

/// Closes the open decisions about `subject`, which is gone: nobody is asked about it any more.
pub async fn close(subject: &str) -> laravel::Result<()> {
    let open = Decision::query()
        .filter(Decision::subject.eq(subject) & Decision::open.eq(true))
        .get()
        .await?;
    shut(open).await
}

/// Closes the open decisions of `kind` that hold something of `subject`: it stopped waiting.
pub async fn close_held(kind: &Kind, subject: &str) -> laravel::Result<()> {
    let open = Decision::query()
        .filter(
            Decision::kind.eq(kind.id)
                & Decision::subject.eq(subject)
                & Decision::open.eq(true)
                & Decision::asked.ne(Ask::Spot),
        )
        .get()
        .await?;
    shut(open).await
}

async fn shut(open: Vec<Decision>) -> laravel::Result<()> {
    for mut decision in open {
        update!(decision { open: false }).await?;
        event_log::append("decision.answered", &decision.id, decision.to_api()).await?;
    }
    Ok(())
}

/// How long a decision nobody checked is kept.
const KEEP_DAYS: i64 = 90;

/// Deletes the decisions the record no longer needs: closed ones nobody checked or answered,
/// past [`KEEP_DAYS`]. A checked one is its kind's evidence and stays. So does what a kind's
/// rules read later: the person's answer to a request (a command refused once is never picked
/// again) and a session that got stuck on a model (its kind of task proves itself again).
pub async fn prune() -> laravel::Result<()> {
    let cutoff = laravel::now().timestamp() - (KEEP_DAYS * 24).hours();
    let deleted = db::query!(
        "DELETE FROM decisions
         WHERE correct IS NULL AND answer IS NULL AND NOT open AND created_at < {cutoff}
           AND facts->>'stuck_on' IS NULL"
    )
    .delete()
    .await?;
    if deleted > 0 {
        tracing::info!(deleted, "pruned the decision record");
    }
    Ok(())
}

/// The newest decisions first: of one kind or all, and only those that wait for an answer
/// (`open`) or only those that don't.
pub async fn list(
    kind: Option<&str>,
    open: Option<bool>,
    limit: u32,
) -> laravel::Result<Vec<Decision>> {
    let mut query = Decision::query();
    if let Some(kind) = kind {
        query = query.filter(Decision::kind.eq(kind));
    }
    if let Some(open) = open {
        query = query.filter(Decision::open.eq(open));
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
