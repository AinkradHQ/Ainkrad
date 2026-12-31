//! The model of a session left on Auto: at watch the agent's own default as before, with the
//! rules' pick recorded beside it; above watch the strongest one, or a faster one for a small
//! task of a kind that went well on one. A session on Auto that gets stuck moves up.
#![allow(clippy::unwrap_used)]

#[path = "support/sessions.rs"]
mod sessions;
#[path = "support/suggestions.rs"]
mod suggestions;

use ainkrad_protocol::link::Down;
use app::models::{Ask, Decision, Kind, Level};
use laravel::db::{self, Json};
use laravel::lottery::Lottery;
use laravel::model::create;
use laravel::testing::prelude::*;
use serde_json::Value;
use sessions::{Socket, account, linked_with, next, paired, project, said, turn_end};
use suggestions::{list, until};

const OPUS: &str = "claude-opus-5";
const SONNET: &str = "claude-sonnet-5";
const HAIKU: &str = "claude-haiku-5";
const RENAME: &str = "Rename the events table to activity";

/// An app and a linked machine whose claude offers three models, its default first.
async fn ready(app: &Application) -> (String, Socket) {
    let (token, _) = paired(app, Kind::App).await;
    let (runner_token, _) = paired(app, Kind::Runner).await;
    account(app, &token, "first@example.com").await;
    let models = json!([{ "id": SONNET, "name": "Sonnet" }, { "id": OPUS, "name": "Opus" }, { "id": HAIKU, "name": "Haiku" }]);
    let agents =
        json!([{ "id": "claude", "name": "Claude Code", "ready": true, "models": models }]);
    (token.clone(), linked_with(app, &runner_token, agents).await)
}

/// Posts a claude session with `extra` in its body; returns its id.
async fn post(app: &Application, token: &str, extra: Value) -> String {
    let mut body = json!({ "project_id": project(app, token).await, "agent": "claude", "prompt": "Why does the importer drop rows on a retry?" });
    body.as_object_mut()
        .unwrap()
        .extend(extra.as_object().unwrap().clone());
    let created = app.post("/api/sessions").token(token).json(body).await;
    created.assert_created();
    created.json()["id"].as_str().unwrap().to_owned()
}

/// The model the next start carries.
async fn started_on(machine: &mut Socket) -> Option<String> {
    let Down::SessionStart(start) = next(machine).await else {
        panic!("expected a start");
    };
    start.model
}

async fn decisions(app: &Application, token: &str) -> Vec<Value> {
    list(app, token, "/api/decisions?kind=session.model").await
}

/// The model Core keeps for `session`: what its next start would carry.
async fn model_of(session: &str) -> Option<String> {
    let kept =
        db::query!("SELECT model FROM sessions WHERE id = {session}").scalar::<Option<String>>();
    kept.await.unwrap().flatten()
}

/// Lets the kind act: 59 checked decisions the person agreed with, then the level.
async fn acting(app: &Application, token: &str) {
    for count in 0..59 {
        create!(Decision {
            id: format!("dec_00_model_{count}"),
            kind: "session.model",
            subject: None::<String>,
            level: Level::Suggest,
            decider: "rules",
            rules: 1,
            facts: json!({}),
            candidates: Json(vec![]),
            chosen: Some("a".to_owned()),
            pick: Some("a".to_owned()),
            blocked: None::<String>,
            expected: None::<String>,
            agrees: None::<bool>,
            asked: Some(Ask::Blind),
            open: false,
            correct: Some(true),
        })
        .await
        .unwrap();
    }
    let act = json!({ "level": "act" });
    let set = (app.patch("/api/decision-kinds/session.model").token(token)).json(act);
    set.await.assert_ok();
    // No spot checks: a session on Auto starts at once.
    Lottery::always_lose();
}

/// The step `call` of a session failing, as a session row.
fn failed(call: u64) -> Value {
    json!({ "kind": "acp", "data": { "sessionUpdate": "tool_call_update", "toolCallId": format!("t{call}"), "status": "failed" } })
}

/// Three steps of `session` that failed, as its next rows from `first`.
async fn fails_three_times(machine: &mut Socket, session: &str, first: u64) {
    let steps = [failed(first), failed(first + 1), failed(first + 2)];
    said(machine, session, first, &steps).await;
}

/// Five renames the person ran on a faster model: each finished its turn, none got stuck.
async fn renames_went_well(app: &Application, token: &str, machine: &mut Socket) {
    for _ in 0..5 {
        let id = post(app, token, json!({ "prompt": RENAME, "model": SONNET })).await;
        started_on(machine).await;
        said(machine, &id, 1, &[turn_end()]).await;
    }
}

#[laravel::test]
async fn at_watch_auto_keeps_the_agents_default_and_records_the_rules_pick(app: Application) {
    let (token, mut machine) = ready(&app).await;
    let id = post(&app, &token, json!({})).await;
    assert_eq!(started_on(&mut machine).await, None);
    assert_eq!(model_of(&id).await, None);

    let made = &decisions(&app, &token).await[0];
    assert_eq!(
        (&made["subject"], &made["level"], &made["decider"]),
        (&json!(id), &json!("watch"), &json!("rules"))
    );
    assert_eq!(
        (&made["chosen"], &made["expected"], &made["agrees"]),
        (&json!(OPUS), &json!(SONNET), &json!(false))
    );
    let fit = |id: &str| {
        let candidates = made["candidates"].as_array().unwrap();
        let of = candidates
            .iter()
            .find(|candidate| candidate["id"] == id)
            .unwrap();
        of["scores"][0].clone()
    };
    assert_eq!(fit(OPUS), json!({ "name": "fit", "value": 2 }));
    assert_eq!(
        (fit(SONNET)["value"].clone(), fit(HAIKU)["value"].clone()),
        (json!(1), json!(0))
    );

    // A model the person asks for is theirs, recorded beside the rules' pick.
    let id = post(&app, &token, json!({ "model": HAIKU })).await;
    assert_eq!(started_on(&mut machine).await.as_deref(), Some(HAIKU));
    let made = &decisions(&app, &token).await[0];
    assert_eq!(
        (&made["subject"], &made["decider"]),
        (&json!(id), &json!("human"))
    );
    assert_eq!(
        (&made["chosen"], &made["pick"]),
        (&json!(HAIKU), &json!(OPUS))
    );
    // The session says whose choice its model is: only this last one is the person's.
    let sessions = list(&app, &token, "/api/sessions").await;
    let auto: Vec<bool> = (sessions.iter())
        .map(|session| session["model_auto"] == json!(true))
        .collect();
    assert_eq!(
        (auto.iter().filter(|auto| **auto).count(), auto.len() - 1),
        (auto.len() - 1, auto.len() - 1)
    );
    let theirs = sessions.iter().find(|session| session["id"] == json!(id));
    assert_eq!(theirs.unwrap()["model_auto"], json!(false));
}

#[laravel::test]
async fn at_suggest_the_person_is_asked_and_the_session_starts_on_their_answer(app: Application) {
    let (token, mut machine) = ready(&app).await;
    let suggest = json!({ "level": "suggest" });
    let set = (app.patch("/api/decision-kinds/session.model").token(&token)).json(suggest);
    set.await.assert_ok();
    Lottery::always_lose();
    let id = post(&app, &token, json!({})).await;

    let asked = decisions(&app, &token).await[0].clone();
    assert_eq!(
        (&asked["asked"], &asked["open"], &asked["pick"]),
        (&json!("suggest"), &json!(true), &json!(OPUS))
    );
    let answer = json!({ "chosen": SONNET });
    let answered = app.post(format!(
        "/api/decisions/{}/answer",
        asked["id"].as_str().unwrap()
    ));
    answered.token(&token).json(answer).await.assert_ok();
    assert_eq!(started_on(&mut machine).await.as_deref(), Some(SONNET));
    assert_eq!(model_of(&id).await.as_deref(), Some(SONNET));
}

#[laravel::test]
async fn a_small_task_gets_a_faster_model_once_its_kind_went_well_on_one(app: Application) {
    let (token, mut machine) = ready(&app).await;
    acting(&app, &token).await;
    post(&app, &token, json!({})).await;
    assert_eq!(started_on(&mut machine).await.as_deref(), Some(OPUS));

    // A rename is a small task, but nothing says yet that a faster model does them well.
    post(&app, &token, json!({ "prompt": RENAME })).await;
    assert_eq!(started_on(&mut machine).await.as_deref(), Some(OPUS));
    // One the person started on a faster one and that never finished a turn proves nothing.
    for _ in 0..5 {
        post(&app, &token, json!({ "prompt": RENAME, "model": SONNET })).await;
        started_on(&mut machine).await;
    }
    post(&app, &token, json!({ "prompt": RENAME })).await;
    assert_eq!(started_on(&mut machine).await.as_deref(), Some(OPUS));
    // Nor does one that was stopped, or one the person moved to another model.
    for at in 0..5 {
        let id = post(&app, &token, json!({ "prompt": RENAME, "model": SONNET })).await;
        started_on(&mut machine).await;
        if at == 0 {
            let config = json!({ "id": "model", "value": OPUS });
            let changed = app.post(format!("/api/sessions/{id}/config")).token(&token);
            changed.json(config).await.assert_status(202);
            assert!(matches!(
                next(&mut machine).await,
                Down::SessionConfig { .. }
            ));
            said(&mut machine, &id, 1, &[turn_end()]).await;
        } else {
            let stopped = json!({ "kind": "turn_end", "data": { "stop_reason": "cancelled" } });
            said(&mut machine, &id, 1, &[stopped]).await;
        }
    }
    post(&app, &token, json!({ "prompt": RENAME })).await;
    assert_eq!(started_on(&mut machine).await.as_deref(), Some(OPUS));
    // The person runs five on a faster one, and none gets stuck.
    renames_went_well(&app, &token, &mut machine).await;
    post(
        &app,
        &token,
        json!({ "prompt": "rename the users table too" }),
    )
    .await;
    assert_eq!(started_on(&mut machine).await.as_deref(), Some(SONNET));
    // Any other task still gets the strongest.
    post(&app, &token, json!({})).await;
    assert_eq!(started_on(&mut machine).await.as_deref(), Some(OPUS));
}

#[laravel::test]
async fn a_stuck_session_on_auto_moves_to_a_stronger_model_once(app: Application) {
    let (token, mut machine) = ready(&app).await;
    acting(&app, &token).await;
    renames_went_well(&app, &token, &mut machine).await;
    let id = post(&app, &token, json!({ "prompt": RENAME })).await;
    assert_eq!(started_on(&mut machine).await.as_deref(), Some(SONNET));

    // One step that reports its failure three times is one failed step.
    said(&mut machine, &id, 1, &[failed(1), failed(1), failed(1)]).await;
    said(&mut machine, &id, 4, &[failed(2), failed(3)]).await;
    let moved = next(&mut machine).await;
    let Down::SessionConfig {
        config_id,
        value,
        note,
        ..
    } = moved
    else {
        panic!("expected its model to change, got {moved:?}");
    };
    assert_eq!((config_id.as_str(), value.as_str()), ("model", OPUS));
    assert_eq!(
        note.as_deref(),
        Some("Moved to Opus: its last 3 steps failed on Sonnet.")
    );
    until("the session shows its new model", async || {
        model_of(&id).await.as_deref() == Some(OPUS)
    })
    .await;
    let made = decisions(&app, &token).await[0].clone();
    assert_eq!(
        (&made["subject"], &made["chosen"]),
        (&json!(id), &json!(OPUS))
    );
    let rejected = (made["candidates"].as_array().unwrap().iter())
        .filter(|candidate| candidate["rejected"] == "Not stronger than the one it got stuck on")
        .count();
    assert_eq!(rejected, 2, "the one it is stuck on, and the faster one");
    let so_far = decisions(&app, &token).await.len();

    // Still failing on the strongest: there is nowhere to move, and nothing more is recorded.
    fails_three_times(&mut machine, &id, 6).await;
    // A session whose model the person chose stays on it: at its start, or while it runs.
    let own = post(&app, &token, json!({ "prompt": RENAME, "model": HAIKU })).await;
    started_on(&mut machine).await;
    fails_three_times(&mut machine, &own, 1).await;
    let set = post(&app, &token, json!({ "prompt": RENAME })).await;
    started_on(&mut machine).await;
    let config = json!({ "id": "model", "value": HAIKU });
    let changed = app
        .post(format!("/api/sessions/{set}/config"))
        .token(&token);
    changed.json(config).await.assert_status(202);
    assert!(matches!(
        next(&mut machine).await,
        Down::SessionConfig { .. }
    ));
    // The apps hear that it left Auto.
    let events = app.get("/api/events").token(&token).await.json();
    let left_auto = |event: &Value| {
        event["kind"] == "session.updated"
            && event["data"]["id"] == set.as_str()
            && event["data"]["model_auto"] == false
    };
    assert!(events.as_array().unwrap().iter().any(left_auto));
    fails_three_times(&mut machine, &set, 1).await;
    // A later row of each session is acked after the earlier ones were looked at.
    said(&mut machine, &id, 9, &[turn_end()]).await;
    said(&mut machine, &own, 4, &[turn_end()]).await;
    said(&mut machine, &set, 4, &[turn_end()]).await;
    until("what each was stuck on is recorded", async || {
        decisions(&app, &token).await.len() == so_far + 4
    })
    .await;
    // Their choice, the decision for the other, and that both got stuck: recorded, never moved.
    let made = decisions(&app, &token).await;
    let theirs = |made: &&Value| made["decider"] == "human" && made["chosen"] == HAIKU;
    assert_eq!(
        made.iter().filter(theirs).count(),
        3,
        "one start, two stuck"
    );
    let of_a_session = made.iter().filter(|made| !made["subject"].is_null());
    assert!(of_a_session.into_iter().all(|made| made["level"] == "act"));
    assert_eq!(model_of(&own).await.as_deref(), Some(HAIKU));
    assert_eq!(model_of(&set).await.as_deref(), Some(HAIKU));

    // One stuck rename, and renames have to prove themselves on the faster model again.
    post(&app, &token, json!({ "prompt": RENAME })).await;
    assert_eq!(started_on(&mut machine).await.as_deref(), Some(OPUS));
}

#[laravel::test]
async fn below_act_a_stuck_session_is_only_recorded(app: Application) {
    let (token, mut machine) = ready(&app).await;
    let id = post(&app, &token, json!({})).await;
    started_on(&mut machine).await;
    fails_three_times(&mut machine, &id, 1).await;
    until("the move it would make is recorded", async || {
        decisions(&app, &token).await.len() == 2
    })
    .await;
    let made = decisions(&app, &token).await[0].clone();
    // At watch it runs on the agent's default, which is what it is stuck on.
    assert_eq!(
        (&made["chosen"], &made["expected"], &made["agrees"]),
        (&json!(OPUS), &json!(SONNET), &json!(false))
    );
    assert_eq!(model_of(&id).await, None);
}
