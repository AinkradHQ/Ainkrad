//! The Brain's writer: the model that words its suggestions is set by the owner, its key is
//! never shown, and its failures are told apart: one of the writer itself makes turns wait, one
//! turn it can't take is passed over. The writer is a fake.
#![allow(clippy::unwrap_used)]

use app::models::Kind;
use laravel::db;
use laravel::http::client;
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/sessions.rs"]
mod sessions;
#[path = "support/suggestions.rs"]
mod suggestions;
use sessions::{paired, said, start, turn_end, typed};
use suggestions::{
    WRITER, lesson, list, ready, rows, says, session, set_writer, suggestions, until, writes,
};

#[laravel::test]
async fn what_the_writer_refuses_is_recorded_and_a_failing_writer_keeps_the_turn(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    let correction = "no, we never deploy on a friday, i told you that already";

    // The writer finds nothing lasting: no suggestion, and the record says why.
    {
        let _http = client::fake().with(WRITER, writes(json!({ "keep": false })));
        session(&app, &mut machine, &token, &project, correction).await;
        assert!(suggestions(&app, &token, "waiting").await.is_empty());
        let made = list(&app, &token, "/api/decisions?kind=brain.keep").await;
        assert_eq!(made.len(), 1);
        assert_eq!(made[0]["chosen"], "skip");
        assert_eq!(made[0]["open"], false);
        assert_eq!(made[0]["candidates"][0]["rejected"], "Nothing in it lasts");
    }

    // An answer code can't read, then a turn the writer itself refuses: each is passed over with
    // the reason, and the turn after it still gets its call.
    {
        let prose = json!({ "choices": [{ "message": { "content": "I can't help with that." } }] });
        let answers = client::sequence()
            .push(client::response().json(prose))
            .push(client::response().status(400));
        let http = client::fake().with(WRITER, answers);
        let first = "from now on tag every release in git, always";
        session(&app, &mut machine, &token, &project, first).await;
        let second = "keep in mind that the staging box is rebuilt every night";
        session(&app, &mut machine, &token, &project, second).await;
        http.assert_sent_count(2);
        let made = list(&app, &token, "/api/decisions?kind=brain.keep").await;
        let why: Vec<&str> = (made.iter())
            .filter_map(|decision| decision["candidates"][0]["rejected"].as_str())
            .collect();
        assert!(why.contains(&"The writer's answer couldn't be read"));
        assert!(why.contains(&"The writer refused the turn"));
        let writer = app.get("/api/brain/writer").token(&token).await.json();
        assert_eq!(writer["failed"], "The writer refused the turn.");
    }

    // The writer refuses the key: the turn waits, and Settings says why.
    let other = "keep in mind that comments here explain why and never what";
    let id = start(&app, &mut machine, &token, json!({ "project_id": project })).await;
    {
        let http = client::fake().with(WRITER, client::response().status(401));
        said(&mut machine, &id, 1, &[typed(other), turn_end()]).await;
        until("Settings says the key was refused", async || {
            let writer = app.get("/api/brain/writer").token(&token).await.json();
            writer["failed"] == "The writer refused the key."
        })
        .await;
        http.assert_sent_count(1);
        assert!(suggestions(&app, &token, "waiting").await.is_empty());
    }

    // A new key: the turn that waited is looked at right away.
    let _http = client::fake().with(WRITER, writes(lesson("Explain why in comments, not what")));
    let set = json!({ "address": "https://writer.test/v1", "model": "small-one", "key": "sk-test-9876543210" });
    assert_eq!(set_writer(&app, &token, set).await["failed"], Value::Null);
    until("the turn that waited is proposed", async || {
        !suggestions(&app, &token, "waiting").await.is_empty()
    })
    .await;
    let waiting = suggestions(&app, &token, "waiting").await;
    assert_eq!(waiting[0]["body"], "Explain why in comments, not what.");
    assert_eq!(waiting[0]["signal"], "remember");
}

#[laravel::test]
async fn turns_that_waited_are_proposed_once_and_a_turn_saved_by_hand_not_at_all(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    set_writer(&app, &token, json!({})).await;
    let mind = "keep in mind that comments here explain why and never what";
    says(&app, &mut machine, &token, &project, mind).await;
    says(&app, &mut machine, &token, &project, mind).await;
    let rollback = "from now on every migration gets a rollback, always";
    let saved = says(&app, &mut machine, &token, &project, rollback).await;
    rows(3, false).await;
    let by_hand = json!({ "body": "Every migration gets a rollback", "kind": "rule", "session_id": saved, "seq": 1 });
    let added = app
        .post("/api/brain/memories")
        .token(&token)
        .json(by_hand)
        .await;
    added.assert_created();

    // The writer comes back: the lesson said twice is one call and one suggestion.
    let http = client::fake().with(WRITER, writes(lesson("Explain why in comments, not what")));
    let on = json!({ "address": "https://writer.test/v1", "model": "small-one" });
    set_writer(&app, &token, on).await;
    rows(3, true).await;
    http.assert_sent_count(1);
    assert_eq!(suggestions(&app, &token, "waiting").await.len(), 1);
}

#[laravel::test]
async fn a_turn_a_new_writer_refuses_does_not_hold_the_turns_behind_it(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    set_writer(&app, &token, json!({})).await;
    let first = "from now on tag every release in git, always";
    says(&app, &mut machine, &token, &project, first).await;
    let second = "keep in mind that comments here explain why and never what";
    says(&app, &mut machine, &token, &project, second).await;
    rows(2, false).await;

    // The writer refuses the first turn before it ever worked: that turn waits, the next one
    // is tried, and it works.
    let answers = client::sequence()
        .push(client::response().status(400))
        .push(writes(lesson("Explain why in comments, not what")))
        .push(client::response().status(400));
    let http = client::fake().with(WRITER, answers);
    let on = json!({ "address": "https://writer.test/v1", "model": "small-one" });
    set_writer(&app, &token, on).await;
    rows(1, true).await;
    http.assert_sent_count(2);
    assert_eq!(suggestions(&app, &token, "waiting").await.len(), 1);

    // The writer works, so the next time the refusal is about that turn: it is passed over.
    app::brain::suggest::pass().await.unwrap();
    rows(2, true).await;
    http.assert_sent_count(3);
    let made = list(&app, &token, "/api/decisions?kind=brain.keep").await;
    let passed = (made.iter())
        .any(|decision| decision["candidates"][0]["rejected"] == "The writer refused the turn");
    assert!(passed);
}

#[laravel::test]
async fn a_writer_that_never_worked_keeps_every_turn(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    // An answer no code can read, from a writer that has not worked yet: it is set up wrong,
    // so the turn waits instead of being passed over.
    let page = client::response().json(json!({ "error": "not a chat API" }));
    let http = client::fake().with(WRITER, page);
    let mind = "keep in mind that comments here explain why and never what";
    says(&app, &mut machine, &token, &project, mind).await;
    until("Settings says the answer couldn't be read", async || {
        let writer = app.get("/api/brain/writer").token(&token).await.json();
        writer["failed"] == "The writer's answer couldn't be read."
    })
    .await;
    http.assert_sent_count(1);
    let looked = db::query!("SELECT count(*) FROM brain_record WHERE weighed_at IS NOT NULL")
        .scalar::<i64>()
        .await
        .unwrap();
    assert_eq!(looked, Some(0));
    assert!(
        list(&app, &token, "/api/decisions?kind=brain.keep")
            .await
            .is_empty()
    );
}

#[laravel::test]
async fn the_writer_is_set_by_the_owner_and_its_key_is_never_shown(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    app.get("/api/brain/writer").await.assert_unauthorized();
    let none = app.get("/api/brain/writer").token(&token).await.json();
    assert_eq!(
        none,
        json!({ "address": "", "model": "", "key_set": false, "daily": 40, "picks": 400,
                "idle": "No writer is set, so no lesson is proposed." })
    );

    for wrong in [
        json!({ "address": "writer.test/v1", "model": "small-one" }),
        json!({ "address": "https://writer.test/v1" }),
        json!({ "address": "https://writer.test/v1", "model": "small-one", "daily": 0 }),
        json!({ "address": "https://writer.test/v1", "model": "small-one", "picks": 5001 }),
    ] {
        let refused = app.put("/api/brain/writer").token(&token).json(wrong).await;
        refused.assert_unprocessable();
    }

    let set = json!({ "address": "https://writer.test/v1/", "model": " small-one ", "key": "sk-test-0123456789", "daily": 5, "picks": 100 });
    let set = set_writer(&app, &token, set).await;
    // The apps are told why nothing is learned yet, whatever stands in the way.
    assert_eq!(
        set,
        json!({ "address": "https://writer.test/v1", "model": "small-one", "key_set": true, "daily": 5, "picks": 100,
                "idle": "The model that reads your sessions isn't loaded on your Core." })
    );
    let stored = db::query!("SELECT value::text FROM settings WHERE key = 'brain.writer'")
        .scalar::<String>()
        .await
        .unwrap()
        .unwrap();
    assert!(!stored.contains("sk-test-0123456789"));

    // Another model, the key left out or empty: it stays. Another address without a key: the
    // key is not sent there. No address: the writer is off and the key gone.
    let model = json!({ "address": "https://writer.test/v1", "model": "other-one", "key": " " });
    assert_eq!(set_writer(&app, &token, model).await["key_set"], true);
    let other = json!({ "address": "http://127.0.0.1:11434/v1", "model": "local-one" });
    let other = set_writer(&app, &token, other).await;
    assert_eq!(other["key_set"], false);
    assert_eq!(
        other["idle"],
        "The writer has no key and hasn't answered yet."
    );
    let off = set_writer(&app, &token, json!({})).await;
    assert_eq!(
        off,
        json!({ "address": "", "model": "", "key_set": false, "daily": 5, "picks": 100,
                "idle": "No writer is set, so no lesson is proposed." })
    );
}
