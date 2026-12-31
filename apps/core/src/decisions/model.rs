//! A kind's decision model. A kind whose question can be put to a model ([`Asks`]) may be given
//! one from the catalog ([`super::deciders`]). It starts beside the rules: it is asked, and its
//! answer is only recorded. Its answer decides once the person says so and it got the kind's
//! test cases right, and then the kind's checks start over, because they were of other answers.
//! A model that fails, or the day's limit, never stops a decision: the rules decide alone.

use std::time::Duration;

use ainkrad_protocol::{Timestamp, api};
use ainkrad_redact::Redactor;
use laravel::db;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::deciders;
use super::{KINDS, Kind, trust};
use crate::http::errors::problem;
use crate::models::Decider;
use crate::settings;

/// The percent of a kind's test cases a model must get right before its answer decides.
pub const PASS: u8 = 95;
/// How long a decision waits for its model.
const WAIT: Duration = Duration::from_secs(4);
/// How long each test case may take.
const TRY: Duration = Duration::from_secs(20);
/// How much of the words a model is given.
const READ: usize = 4000;

/// What a kind asks a model: one question, answered yes or no.
pub struct Asks {
    pub instructions: &'static str,
    /// The state a case is asked about.
    pub state: fn(&str) -> Value,
    /// The option a yes stands for: how a model's answer compares with the person's.
    pub yes: &'static str,
    /// Made-up cases and their answers. A model decides only after it got these right.
    pub cases: &'static [(&'static str, bool)],
}

/// What a kind's model answered about one decision, kept among the decision's facts.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Judged {
    /// The decider's id, name and model when it was asked.
    pub id: String,
    pub name: String,
    pub model: String,
    /// How sure it was of yes, in thousandths.
    pub yes: u16,
    /// Its answer decides. False: it is only recorded.
    pub live: bool,
}

impl Judged {
    /// What a live model says; `None` while its answer is only recorded.
    pub fn says(&self) -> Option<bool> {
        self.live.then_some(self.yes >= 500)
    }

    pub fn to_api(&self) -> api::DecisionModel {
        api::DecisionModel {
            name: self.name.clone(),
            model: self.model.clone(),
            yes: u8::try_from(self.yes / 10).unwrap_or(100),
            live: self.live,
        }
    }
}

/// The model a kind was given, as it is kept in settings.
#[derive(Default, Serialize, Deserialize)]
struct Given {
    decider: String,
    live: bool,
    tried: Option<api::Tally>,
    /// Since when the kind has this decider as it is now: what it answered before, as another
    /// model or at another address, isn't its record.
    since: Option<Timestamp>,
}

fn key(kind: &Kind) -> String {
    format!("decisions.{}.model", kind.id)
}

async fn given(kind: &Kind) -> laravel::Result<Option<Given>> {
    Ok((settings::get(&key(kind)).await?).and_then(|value| serde_json::from_value(value).ok()))
}

async fn give(kind: &Kind, given: Option<&Given>) -> laravel::Result<()> {
    settings::set(&key(kind), serde_json::to_value(given)?).await
}

/// Asks the model of `kind` about `words`, with secrets masked. `None` when the kind has none,
/// the day's limit is reached, or the model gave no answer: the rules then decide alone.
pub async fn judge(kind: &Kind, words: &str) -> Option<Judged> {
    let asks = kind.asks?;
    match judged(kind, asks, words).await {
        Ok(judged) => judged,
        Err(error) => {
            tracing::warn!(kind = kind.id, %error, "couldn't ask a kind's decision model");
            None
        }
    }
}

async fn judged(kind: &Kind, asks: &Asks, words: &str) -> laravel::Result<Option<Judged>> {
    let Some(given) = given(kind).await? else {
        return Ok(None);
    };
    if !deciders::within_limits().await? {
        return Ok(None);
    }
    let decider = deciders::find(&given.decider).await?;
    let words: String = Redactor::new().text(words).chars().take(READ).collect();
    let state = (asks.state)(&words);
    let said = deciders::ask(&decider, asks.instructions, &state, WAIT).await;
    Ok(said.ok().map(|said| Judged {
        id: decider.id,
        name: decider.name,
        model: decider.model,
        yes: (said.yes * 1000.0).round() as u16,
        live: given.live,
    }))
}

/// Gives `kind` the decider `id` (none: takes its model away), deciding (`live`) or only
/// recorded. Deciding needs the kind's test cases right first, and starts the kind's checks over.
pub async fn set(kind: &Kind, id: Option<&str>, live: bool) -> laravel::Result<()> {
    let Some(asks) = kind.asks else {
        return Err(problem(
            422,
            "This kind of decision has no question for a model.",
        ));
    };
    let before = given(kind).await?;
    let was_live = before.as_ref().is_some_and(|given| given.live);
    let Some(id) = id else {
        give(kind, None).await?;
        return match was_live {
            true => trust::restart(kind, "Its model was taken away.").await,
            false => trust::announce(kind).await,
        };
    };
    let decider = deciders::find(id).await?;
    let same = before.filter(|given| given.decider == id);
    let mut now = Given {
        decider: id.to_owned(),
        live: false,
        tried: same.as_ref().and_then(|given| given.tried),
        since: (same.as_ref().and_then(|given| given.since))
            .or_else(|| Some(laravel::now().timestamp())),
    };
    if live {
        deciders::allowed_today().await?;
        let tried = tried(&decider, asks).await?;
        // The try took a while: it only counts for the model it was made with.
        let after = deciders::find(id).await?;
        if (&after.address, &after.model, after.shape)
            != (&decider.address, &decider.model, decider.shape)
        {
            return Err(problem(
                409,
                "This model was changed while it was tried. Try it again.",
            ));
        }
        now.tried = Some(tried);
        if u64::from(tried.right) * 100 < u64::from(tried.of) * u64::from(PASS) {
            give(kind, Some(&now)).await?;
            if was_live {
                trust::restart(kind, "Its model no longer decides.").await?;
            } else {
                trust::announce(kind).await?;
            }
            return Err(problem(
                422,
                format!(
                    "It got {} of this kind's {} test cases right. It needs {PASS}% before it decides.",
                    tried.right, tried.of
                ),
            ));
        }
        now.live = true;
    }
    let changed = now.live != was_live || (now.live && same.is_none());
    give(kind, Some(&now)).await?;
    match changed {
        true => trust::restart(kind, "Its model changed.").await,
        false => trust::announce(kind).await,
    }
}

/// How `decider` does on the test cases of a kind: every case is asked, and a case it gives no
/// answer for stops the try with the reason.
// ponytail: one case after another, a few seconds in all. Ask them together if a kind's set grows.
async fn tried(decider: &Decider, asks: &Asks) -> laravel::Result<api::Tally> {
    let mut right = 0;
    for (words, answer) in asks.cases {
        let state = (asks.state)(words);
        let said = deciders::ask(decider, asks.instructions, &state, TRY)
            .await
            .map_err(|why| problem(422, format!("It couldn't be tried. {why}")))?;
        right += u32::from((said.yes >= 0.5) == *answer);
    }
    Ok(api::Tally {
        right,
        of: u32::try_from(asks.cases.len()).unwrap_or(u32::MAX),
    })
}

/// The model of `kind` as the apps see it; `None` for a kind that can't have one.
pub async fn describe(kind: &Kind) -> laravel::Result<Option<api::KindModel>> {
    let Some(asks) = kind.asks else {
        return Ok(None);
    };
    let Some(given) = given(kind).await? else {
        return Ok(Some(api::KindModel {
            pass: PASS,
            ..api::KindModel::default()
        }));
    };
    let (id, decider, yes) = (kind.id, &given.decider, asks.yes);
    let since = given.since.unwrap_or(Timestamp::UNIX_EPOCH);
    // By its model's name too: an answer that was on its way when the model changed is the old one's.
    let agreed = db::query!(
        "SELECT count(*) AS of,
                count(*) FILTER (WHERE ((facts->'model'->>'yes')::int >= 500) = (answer = {yes})) AS right
         FROM decisions
         WHERE kind = {id} AND facts->'model'->>'id' = {decider} AND answer IS NOT NULL
           AND created_at >= {since}
           AND facts->'model'->>'model' = (SELECT model FROM deciders WHERE id = {decider})"
    )
    .select_one_as::<Agreed>()
    .await?;
    let agreed = agreed.map_or_else(api::Tally::default, |agreed| api::Tally {
        right: u32::try_from(agreed.right).unwrap_or(u32::MAX),
        of: u32::try_from(agreed.of).unwrap_or(u32::MAX),
    });
    Ok(Some(api::KindModel {
        decider: Some(given.decider.into()),
        live: given.live,
        tried: given.tried,
        agreed,
        pass: PASS,
    }))
}

#[derive(db::FromRow)]
struct Agreed {
    of: i64,
    right: i64,
}

/// The decider `id` is asked another way, somewhere else or as another model: where it
/// decided, it is only recorded again until it is tried as it is now.
pub async fn replaced(id: &str) -> laravel::Result<()> {
    for kind in KINDS {
        let Some(mut given) = given(kind).await?.filter(|given| given.decider == id) else {
            continue;
        };
        let was_live = std::mem::take(&mut given.live);
        given.tried = None;
        given.since = Some(laravel::now().timestamp());
        give(kind, Some(&given)).await?;
        match was_live {
            true => trust::restart(kind, "Its model changed.").await?,
            false => trust::announce(kind).await?,
        }
    }
    Ok(())
}

/// The decider `id` leaves the catalog: no kind has it any more.
pub async fn removed(id: &str) -> laravel::Result<()> {
    for kind in KINDS {
        if (given(kind).await?).is_some_and(|given| given.decider == id) {
            set(kind, None, false).await?;
        }
    }
    Ok(())
}
