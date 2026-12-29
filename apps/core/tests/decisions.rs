//! The decision record: a new AI Session's machine and account are decided by rules, recorded
//! with every option's fate, and compared in shadow with the code from before.
#![allow(clippy::unwrap_used)]

#[path = "support/sessions.rs"]
mod support;

use app::models::Kind;
use laravel::testing::prelude::*;
use serde_json::Value;
use support::*;

/// The newest decision of `kind`.
async fn decision(app: &Application, token: &str, kind: &str) -> Value {
    let listed = app
        .get(format!("/api/decisions?kind={kind}"))
        .token(token)
        .await;
    listed.assert_ok();
    listed.json()[0].clone()
}

async fn live(app: &Application, token: &str) {
    for kind in ["session.machine", "session.account"] {
        let changed = app
            .patch(format!("/api/decision-kinds/{kind}"))
            .token(token)
            .json(json!({ "mode": "live" }))
            .await;
        changed.assert_ok();
        assert_eq!(changed.json()["mode"], "live");
    }
}

#[laravel::test]
async fn a_new_session_records_its_machine_and_account_in_shadow(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, runner) = paired(&app, Kind::Runner).await;
    let (_, offline) = paired(&app, Kind::Runner).await;
    let first = account(&app, &token, "first@example.com").await;
    account(&app, &token, "second@example.com").await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({})).await;

    let made = decision(&app, &token, "session.machine").await;
    assert_eq!(made["subject"], id);
    assert_eq!(
        (&made["mode"], &made["decider"]),
        (&json!("shadow"), &json!("rules"))
    );
    assert_eq!(
        (&made["chosen"], &made["expected"], &made["agrees"]),
        (&json!(runner), &json!(runner), &json!(true))
    );
    let candidates = made["candidates"].as_array().unwrap();
    let of = |id: &str| candidates.iter().find(|c| c["id"] == id).unwrap().clone();
    assert_eq!(
        of(&runner)["scores"],
        json!([{ "name": "free_slots", "value": 1 }, { "name": "ran_project", "value": 0 }])
    );
    assert_eq!(of(&offline)["rejected"], "It is offline");
    assert!(made.get("facts").is_none(), "facts stay in Core");

    let made = decision(&app, &token, "session.account").await;
    assert_eq!(made["subject"], id);
    assert_eq!(
        (&made["chosen"], &made["agrees"]),
        (&json!(first), &json!(true))
    );
    assert_eq!(made["candidates"][0]["label"], "first@example.com");

    let events = app.get("/api/events").token(&token).await.json();
    let said: Vec<&Value> = events
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| e["kind"] == "decision.made")
        .collect();
    assert_eq!(said.len(), 2);
    assert_eq!(said[1]["data"]["kind"], "session.machine");
}

#[laravel::test]
async fn a_live_kind_decides_what_happens(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, runner) = paired(&app, Kind::Runner).await;
    let first = account(&app, &token, "first@example.com").await;
    live(&app, &token).await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({})).await;

    let session = app
        .get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(
        (&session["runner_id"], &session["login_id"]),
        (&json!(runner), &json!(first))
    );
    let made = decision(&app, &token, "session.machine").await;
    assert_eq!(
        (&made["mode"], &made["chosen"]),
        (&json!("live"), &json!(runner))
    );
    assert!(made.get("agrees").is_none() && made.get("expected").is_none());
}

#[laravel::test]
async fn a_machine_the_person_asked_for_is_their_decision(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, runner) = paired(&app, Kind::Runner).await;
    account(&app, &token, "first@example.com").await;
    let mut machine = linked(&app, &runner_token).await;
    start(&app, &mut machine, &token, json!({ "runner_id": runner })).await;

    let made = decision(&app, &token, "session.machine").await;
    assert_eq!(
        (&made["decider"], &made["chosen"], &made["agrees"]),
        (&json!("human"), &json!(runner), &json!(true))
    );
}

#[laravel::test]
async fn no_machine_is_refused_with_the_same_words_in_shadow_and_live(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    paired(&app, Kind::Runner).await;
    account(&app, &token, "first@example.com").await;
    let body = json!({ "project_id": project(&app, &token).await, "agent": "claude", "prompt": "Fix login" });
    let words = "No machine is online. Join one, or start one that has joined.";

    let refused = app
        .post("/api/sessions")
        .token(&token)
        .json(body.clone())
        .await;
    refused.assert_status(422);
    assert_eq!(refused.json()["error"]["message"], words);
    let made = decision(&app, &token, "session.machine").await;
    assert_eq!(
        (&made["blocked"], &made["agrees"]),
        (&json!(words), &json!(true))
    );
    assert!(made.get("chosen").is_none());

    live(&app, &token).await;
    let refused = app.post("/api/sessions").token(&token).json(body).await;
    refused.assert_status(422);
    assert_eq!(refused.json()["error"]["message"], words);
}

#[laravel::test]
async fn the_record_decides_the_same_again(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    account(&app, &token, "first@example.com").await;
    let mut machine = linked(&app, &runner_token).await;
    start(&app, &mut machine, &token, json!({})).await;

    app.command("decisions:replay")
        .await
        .assert_successful()
        .assert_output_contains("session.machine: 1 decided again, 0 differ")
        .assert_output_contains("session.account: 1 decided again, 0 differ");
}

#[laravel::test]
async fn kinds_start_in_shadow_and_an_unknown_one_is_not_found(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let kinds = app.get("/api/decision-kinds").token(&token).await.json();
    assert_eq!(
        kinds,
        json!([
            { "id": "session.machine", "title": "Which machine an AI Session runs on", "mode": "shadow" },
            { "id": "session.account", "title": "Which account an AI Session uses", "mode": "shadow" },
        ])
    );
    let missing = app
        .patch("/api/decision-kinds/nope")
        .token(&token)
        .json(json!({ "mode": "live" }))
        .await;
    missing.assert_status(404);
}
