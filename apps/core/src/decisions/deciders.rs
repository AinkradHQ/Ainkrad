//! Decision models: the catalog the person keeps, and the one way any of them is asked. A model
//! answers a yes-or-no question about a state; which kinds ask one, and what its answer is
//! worth, is [`super::model`]'s. Models are data: another one is another row, never other code.
//! What they are asked in a day is limited, by count and by what they report as cost.

use std::time::{Duration, Instant};

use ainkrad_protocol::api;
use ainkrad_protocol::ids::DeciderId;
use laravel::http::client;
use laravel::model::{create, update};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::{away, model, trust};
use crate::event_log;
use crate::http::errors::problem;
use crate::models::{Decider, Shape};
use crate::settings;

const DAILY: &str = "decisions.models.daily";
const BUDGET: &str = "decisions.models.budget";
const USED: &str = "decisions.models.used";
/// The most questions a day, and the most dollars, until the person sets other numbers.
const QUESTIONS: u32 = 500;
const DOLLARS: f64 = 1.0;
/// How long a test question may take.
const TEST: Duration = Duration::from_secs(20);

/// A decider to add, or what to make of one that exists.
pub struct Edit {
    pub name: String,
    pub shape: Shape,
    pub address: String,
    pub model: String,
    /// `None` or empty keeps the key that is saved, while the address stays the same.
    pub key: Option<String>,
}

impl Edit {
    /// Trimmed, or why it can't be saved.
    fn checked(mut self) -> laravel::Result<Self> {
        self.name = self.name.trim().to_owned();
        self.address = self.address.trim().to_owned();
        self.model = self.model.trim().to_owned();
        self.key = (self.key.take()).map(|key| key.trim().to_owned());
        if self.name.is_empty() {
            return Err(problem(422, "Give the model a name."));
        }
        if !self.address.starts_with("https://") && !self.address.starts_with("http://") {
            return Err(problem(422, "The address starts with https:// or http://."));
        }
        if self.model.is_empty() {
            return Err(problem(422, "Name the model to use at that address."));
        }
        // An alias moves to another model without a word: what was tried is then not what decides.
        if self.model.to_lowercase().ends_with("latest") {
            return Err(problem(
                422,
                "Name one version of the model, not its latest.",
            ));
        }
        Ok(self)
    }
}

/// What a model answered.
pub struct Said {
    /// How sure it is of yes, from 0 to 1.
    pub yes: f64,
    /// What the call cost in US dollars, when the model says.
    pub cost: f64,
}

/// What the models were asked today.
#[derive(Default, Serialize, Deserialize)]
struct Used {
    day: String,
    asked: u32,
    usd: f64,
}

/// Every decider, in the order they were added.
pub async fn list() -> laravel::Result<Vec<Decider>> {
    Decider::query().order_by(Decider::id).get().await
}

/// The decider `id`.
pub async fn find(id: &str) -> laravel::Result<Decider> {
    (Decider::query().filter(Decider::id.eq(id)).first().await?)
        .ok_or_else(|| problem(404, "There is no such model."))
}

/// Adds a decider to the catalog.
pub async fn add(edit: Edit) -> laravel::Result<Decider> {
    let edit = edit.checked()?;
    let decider = create!(Decider {
        id: String::from(DeciderId::generate()),
        name: edit.name,
        shape: edit.shape,
        address: edit.address,
        model: edit.model,
        key: edit.key.filter(|key| !key.is_empty()),
        failed: None::<String>,
    })
    .await?;
    changed(&decider.id).await?;
    Ok(decider)
}

/// Changes the decider `id`. Asked another way, somewhere else or as another model, it is
/// another model: the kinds it decided for only record its answers again until it is tried.
pub async fn change(id: &str, edit: Edit) -> laravel::Result<Decider> {
    let edit = edit.checked()?;
    let mut decider = find(id).await?;
    let moved = edit.address != decider.address;
    let another = moved || edit.model != decider.model || edit.shape != decider.shape;
    // A key is for the address it was saved with.
    let key = match edit.key.filter(|key| !key.is_empty()) {
        Some(key) => Some(key),
        None if moved => None,
        None => decider.key.as_deref().cloned(),
    };
    // Together: a model that was never tried mustn't be left deciding.
    laravel::db::transaction(async |_| {
        update!(decider {
            name: edit.name,
            shape: edit.shape,
            address: edit.address,
            model: edit.model,
            key,
            failed: None::<String>,
        })
        .await?;
        if another {
            model::replaced(id).await?;
        }
        changed(id).await?;
        Ok(decider)
    })
    .await
}

/// Takes the decider `id` out of the catalog, and from every kind that has it.
pub async fn remove(id: &str) -> laravel::Result<()> {
    let decider = find(id).await?;
    model::removed(id).await?;
    decider.delete().await?;
    changed(id).await
}

async fn changed(id: &str) -> laravel::Result<()> {
    event_log::append("deciders.changed", id, json!({ "id": id })).await?;
    Ok(())
}

/// Asks the decider `id` one question with a known answer.
pub async fn test(id: &str) -> laravel::Result<api::DeciderTest> {
    let decider = find(id).await?;
    allowed_today().await?;
    let started = Instant::now();
    let state = json!({ "said": "Two plus two is four." });
    let answered = ask(&decider, "Is the statement true?", &state, TEST).await;
    let failed = match answered {
        Ok(said) if said.yes >= 0.5 => None,
        Ok(_) => Some("It answered a plain question wrong.".to_owned()),
        Err(why) => Some(why),
    };
    Ok(api::DeciderTest {
        ok: failed.is_none(),
        ms: u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX),
        failed,
    })
}

/// Puts one yes-or-no question about `state` to `decider`: what it answered, or why it gave no
/// answer, in a sentence for the person. The outcome is kept on the decider and counted in the
/// day's use. Nothing of `state` is logged.
pub async fn ask(
    decider: &Decider,
    instructions: &str,
    state: &Value,
    wait: Duration,
) -> Result<Said, String> {
    let (answered, cost) = call(decider, instructions, state, wait).await;
    let failed = answered.as_ref().err().cloned();
    if let Err(error) = noted(decider, failed, cost).await {
        tracing::warn!(decider = %decider.id, %error, "couldn't note what a decision model's call gave");
    }
    answered.map(|yes| Said { yes, cost })
}

async fn noted(decider: &Decider, failed: Option<String>, cost: f64) -> laravel::Result<()> {
    if failed != decider.failed {
        let id = &decider.id;
        laravel::db::query!("UPDATE deciders SET failed = {failed} WHERE id = {id}")
            .update()
            .await?;
    }
    // ponytail: read, then written. Two questions at once can count as one; lock the row if
    // the limits are ever tight enough for that to matter.
    let mut used = used().await?;
    used.asked += 1;
    used.usd += cost;
    settings::set(USED, serde_json::to_value(&used)?).await
}

/// The model's yes, between 0 and 1, or why it gave none; and what the call cost, which an
/// answer that can't be read costs too.
async fn call(
    decider: &Decider,
    instructions: &str,
    state: &Value,
    wait: Duration,
) -> (Result<f64, String>, f64) {
    let response = match send(decider, instructions, state, wait).await {
        Ok(response) => response,
        Err(why) => return (Err(why), 0.0),
    };
    let unreadable = || "The model's answer couldn't be read.".to_owned();
    let Ok(body) = response.json::<Value>() else {
        return (Err(unreadable()), 0.0);
    };
    let yes = match decider.shape {
        Shape::State | Shape::Input => body["answers"]["q"]["noul"].as_f64(),
        Shape::Chat => {
            // The first word, whole: "Not sure" and "Note that" are no answer.
            let said = (body["choices"][0]["message"]["content"].as_str())
                .unwrap_or_default()
                .to_lowercase();
            match said
                .split(|c: char| !c.is_alphabetic())
                .find(|word| !word.is_empty())
            {
                Some("yes") => Some(1.0),
                Some("no") => Some(0.0),
                _ => None,
            }
        }
    };
    let yes = yes
        .filter(|yes| (0.0..=1.0).contains(yes))
        .ok_or_else(unreadable);
    (yes, body["usage"]["cost"].as_f64().unwrap_or(0.0).max(0.0))
}

async fn send(
    decider: &Decider,
    instructions: &str,
    state: &Value,
    wait: Duration,
) -> Result<client::Response, String> {
    let question = json!({ "q": { "type": "noul", "instructions": instructions } });
    let body = match decider.shape {
        Shape::State => json!({ "model": decider.model, "state": state, "questions": question }),
        Shape::Input => {
            json!({ "model": decider.model, "input": state.to_string(), "questions": question })
        }
        Shape::Chat => json!({
            "model": decider.model,
            "temperature": 0,
            "max_tokens": 5,
            "messages": [
                { "role": "system", "content": format!("{instructions} Answer with one word: yes or no.") },
                { "role": "user", "content": state.to_string() },
            ],
        }),
    };
    // No redirects: the key and the words go to the address the person gave, nowhere else.
    let mut request = (client::post(&decider.address).accept_json())
        .timeout(wait)
        .configure_transport(|transport| {
            transport.redirect(client::reqwest::redirect::Policy::none())
        })
        .json(body);
    if let Some(key) = decider.key.as_deref() {
        request = match decider.shape {
            Shape::Input => request.header("x-goog-api-key", key),
            Shape::State | Shape::Chat => request.token(key),
        };
    }
    let response = request.await.map_err(|error| match error.is_timeout() {
        true => "The model didn't answer in time.".to_owned(),
        false => "The model can't be reached at that address.".to_owned(),
    })?;
    if !response.successful() {
        return Err(match response.status().as_u16() {
            401 | 403 => "The model refused the key.".to_owned(),
            404 => "Nothing answers at that address, or it doesn't know that model.".to_owned(),
            429 => "The model is at its limit, or the key has no credit.".to_owned(),
            status => format!("The model answered {status}."),
        });
    }
    Ok(response)
}

/// Today's use; a count of another day is over.
async fn used() -> laravel::Result<Used> {
    let today = laravel::now().date().to_string();
    let used: Used = (settings::get(USED).await?)
        .and_then(|value| serde_json::from_value(value).ok())
        .unwrap_or_default();
    Ok(match used.day == today {
        true => used,
        false => Used {
            day: today,
            ..Used::default()
        },
    })
}

async fn daily() -> laravel::Result<u32> {
    let daily = settings::get(DAILY).await?.and_then(|value| value.as_u64());
    Ok(daily.map_or(QUESTIONS, |daily| u32::try_from(daily).unwrap_or(u32::MAX)))
}

async fn budget() -> laravel::Result<f64> {
    let budget = settings::get(BUDGET)
        .await?
        .and_then(|value| value.as_f64());
    Ok(budget.unwrap_or(DOLLARS))
}

/// Whether a model may be asked another question today.
pub async fn within_limits() -> laravel::Result<bool> {
    let used = used().await?;
    Ok(used.asked < daily().await? && used.usd < budget().await?)
}

/// Refuses when the day's limit is reached: a try the person starts counts like any question.
pub async fn allowed_today() -> laravel::Result<()> {
    match within_limits().await? {
        true => Ok(()),
        false => Err(problem(
            422,
            "Decision models reached today's limit. Raise it in Settings, or try tomorrow.",
        )),
    }
}

/// Autonomy as the apps see it: the pause, the day's limits and what was used of them, and
/// whether the person is away.
pub async fn autonomy() -> laravel::Result<api::Autonomy> {
    let used = used().await?;
    let away = away::read().await;
    Ok(api::Autonomy {
        away: away.on,
        away_by: away.by,
        away_since: away.since,
        away_after: away.after,
        away_edits: away.edits,
        away_stop: away.stop,
        paused: trust::paused().await,
        target: trust::target().await,
        daily: daily().await?,
        budget_usd: budget().await?,
        asked: used.asked,
        spent_usd: used.usd,
    })
}

/// Sets the day's limits; what is `None` stays.
pub async fn set_limits(daily: Option<u32>, budget_usd: Option<f64>) -> laravel::Result<()> {
    if let Some(daily) = daily {
        settings::set(DAILY, daily.into()).await?;
    }
    if let Some(budget) = budget_usd {
        settings::set(BUDGET, budget.into()).await?;
    }
    Ok(())
}
