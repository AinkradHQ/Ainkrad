//! The Brain's suggestions (B3): something the person typed in two sessions, asked to be
//! remembered or corrected the agent with is worded by the writer model and put to them as a
//! `brain.keep` decision. Nothing is saved before they keep it, and what they skipped is not
//! proposed again. The model is the tests' stand-in (`BRAIN_MODEL=words`), the writer a fake.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use app::models::Kind;
use laravel::db;
use laravel::http::client;
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/sessions.rs"]
mod sessions;
use sessions::{Socket, chunk, linked, paired, project, said, start, turn_end, typed};

const WRITER: &str = "writer.test/v1/chat/completions";
/// A turn that reads as lasting to the stand-in model.
const RULE: &str = "always run the linter before every commit and never skip it";

/// The writer's answer to one turn.
fn writes(answer: Value) -> client::FakeResponse {
    client::response()
        .json(json!({ "choices": [{ "message": { "content": answer.to_string() } }] }))
}

/// A sentence to keep, as the writer answers it.
fn lesson(sentence: &str) -> Value {
    json!({ "keep": true, "sentence": sentence, "kind": "rule", "why": "", "relation": "new", "note": 0 })
}

async fn set_writer(app: &Application, token: &str, body: Value) -> Value {
    let set = app.put("/api/brain/writer").token(token).json(body).await;
    set.assert_ok();
    set.json()
}

/// An app, a machine and a project, with the model loaded and a writer set.
async fn ready(app: &Application) -> (String, Socket, String) {
    app::brain::meaning::start().await.unwrap();
    let (token, _) = paired(app, Kind::App).await;
    let (runner_token, _) = paired(app, Kind::Runner).await;
    let machine = linked(app, &runner_token).await;
    let writer = json!({ "address": "https://writer.test/v1/", "model": "small-one", "key": "sk-test-0123456789" });
    set_writer(app, &token, writer).await;
    let project = project(app, &token).await;
    (token, machine, project)
}

/// A session of `project` in which the person typed `text`, once Core has looked at the turn.
async fn session(
    app: &Application,
    machine: &mut Socket,
    token: &str,
    project: &str,
    text: &str,
) -> String {
    let id = start(app, machine, token, json!({ "project_id": project })).await;
    let rows = [typed(text), chunk("Done, as you asked."), turn_end()];
    said(machine, &id, 1, &rows).await;
    for _ in 0..100 {
        let weighed = db::query!(
            "SELECT count(*) FROM brain_record WHERE session_id = {id} AND origin = 'typed' AND weighed_at IS NOT NULL"
        )
        .scalar::<i64>()
        .await
        .unwrap();
        if weighed == Some(1) {
            return id;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the turn was never looked at");
}

/// A session of `project` in which the person typed `text`; Core has not looked at it yet.
async fn says(
    app: &Application,
    machine: &mut Socket,
    token: &str,
    project: &str,
    text: &str,
) -> String {
    let id = start(app, machine, token, json!({ "project_id": project })).await;
    said(machine, &id, 1, &[typed(text), turn_end()]).await;
    id
}

/// Waits until `count` typed rows have their vector (`looked` false) or were looked at.
async fn rows(count: i64, looked: bool) {
    for _ in 0..100 {
        let done = db::query!(
            "SELECT count(*) FROM brain_record r JOIN brain_meaning m USING (session_id, seq, origin)
             WHERE r.origin = 'typed' AND (r.weighed_at IS NOT NULL OR NOT {looked})"
        )
        .scalar::<i64>()
        .await
        .unwrap();
        if done == Some(count) {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("{count} typed rows never got that far");
}

async fn list(app: &Application, token: &str, path: &str) -> Vec<Value> {
    let listed = app.get(path).token(token).await;
    listed.assert_ok();
    listed.json().as_array().unwrap().clone()
}

/// The suggestions in `state`.
async fn suggestions(app: &Application, token: &str, state: &str) -> Vec<Value> {
    let mut all = list(app, token, "/api/brain/suggestions").await;
    all.retain(|suggestion| suggestion["state"] == state);
    all
}

async fn answer(app: &Application, token: &str, decision: &Value, chosen: &str) -> Value {
    let id = decision["id"].as_str().unwrap();
    let answered = app
        .post(format!("/api/decisions/{id}/answer"))
        .token(token)
        .json(json!({ "chosen": chosen }))
        .await;
    answered.assert_ok();
    answered.json()
}

#[laravel::test]
async fn what_was_said_in_two_sessions_is_proposed_and_kept_as_a_memory(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    let mut same = lesson("Run the linter before every commit");
    same["relation"] = json!("same");
    same["note"] = json!(1);
    let answers = client::sequence()
        .push(writes(lesson("Run the linter before every commit")))
        .push(writes(same));
    let http = client::fake().with(WRITER, answers);

    // Said once: nothing says it lasts, and the writer isn't asked.
    session(&app, &mut machine, &token, &project, RULE).await;
    http.assert_nothing_sent();
    assert!(suggestions(&app, &token, "waiting").await.is_empty());

    // Said again in another session: the writer words it, and the person is asked.
    let second = session(&app, &mut machine, &token, &project, RULE).await;
    let waiting = suggestions(&app, &token, "waiting").await;
    assert_eq!(waiting.len(), 1);
    let suggestion = &waiting[0];
    assert_eq!(suggestion["body"], "Run the linter before every commit.");
    assert_eq!(suggestion["kind"], "rule");
    assert_eq!(suggestion["signal"], "repeat");
    assert_eq!(suggestion["project_id"], project.as_str());
    assert_eq!(suggestion["source"]["session_id"], second.as_str());
    assert_eq!(suggestion["source"]["seq"], 1);

    // The writer got the person's words, the agent's message before them, and the key.
    let sent = http.sent();
    assert_eq!(sent.len(), 1);
    assert!(sent[0].has_header("authorization", "Bearer sk-test-0123456789"));
    let asked = sent[0].data();
    assert_eq!(asked["model"], "small-one");
    let given = asked["messages"][1]["content"].as_str().unwrap();
    assert!(given.contains(RULE) && given.contains("AGENT:"));

    // The decision shows its pick, because the sentence is the pick.
    let open = list(&app, &token, "/api/decisions?kind=brain.keep&open=true").await;
    assert_eq!(open.len(), 1);
    assert_eq!(open[0]["subject"], suggestion["id"]);
    assert_eq!(open[0]["asked"], "suggest");
    assert_eq!(open[0]["pick"], "keep");
    assert!(list(&app, &token, "/api/brain/memories").await.is_empty());

    // Kept: it is a memory with its source, the answer checked the pick, and nothing waits.
    let answered = answer(&app, &token, &open[0], "keep").await;
    assert_eq!(answered["right"], true);
    // It stays listed as kept: the decision record still shows its sentence.
    assert_eq!(
        suggestions(&app, &token, "kept").await[0]["id"],
        suggestion["id"]
    );
    let memories = list(&app, &token, "/api/brain/memories").await;
    assert_eq!(memories.len(), 1);
    assert_eq!(memories[0]["body"], "Run the linter before every commit.");
    assert_eq!(memories[0]["via"], "suggested");
    assert_eq!(memories[0]["project_id"], project.as_str());
    assert_eq!(memories[0]["source"]["session_id"], second.as_str());
    assert!(suggestions(&app, &token, "waiting").await.is_empty());

    // Said a third time: the writer is given the memory, sees it says the same, and nothing
    // is proposed. (Had the words changed the rule, it would propose to replace the memory.)
    session(&app, &mut machine, &token, &project, RULE).await;
    let sent = http.sent();
    assert_eq!(sent.len(), 2);
    let given = sent[1].data()["messages"][1]["content"].to_string();
    assert!(given.contains("Run the linter before every commit."));
    assert!(suggestions(&app, &token, "waiting").await.is_empty());
    let newest = &list(&app, &token, "/api/decisions?kind=brain.keep").await[0];
    assert_eq!(newest["chosen"], "skip");
    assert_eq!(
        newest["candidates"][0]["rejected"],
        "A memory says it already"
    );

    // The person deletes the memory: said again, it is not proposed, and costs no call.
    let id = memories[0]["id"].as_str().unwrap();
    let deleted = app
        .delete(format!("/api/brain/memories/{id}"))
        .token(&token)
        .await;
    deleted.assert_ok();
    session(&app, &mut machine, &token, &project, RULE).await;
    http.assert_sent_count(2);
    assert!(suggestions(&app, &token, "waiting").await.is_empty());
}

#[laravel::test]
async fn a_skipped_lesson_is_not_proposed_again(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    let http = client::fake().with(WRITER, writes(lesson("Run the linter before every commit")));
    session(&app, &mut machine, &token, &project, RULE).await;
    session(&app, &mut machine, &token, &project, RULE).await;
    let open = list(&app, &token, "/api/decisions?kind=brain.keep&open=true").await;
    let answered = answer(&app, &token, &open[0], "skip").await;
    assert_eq!(answered["right"], false);
    assert_eq!(suggestions(&app, &token, "skipped").await.len(), 1);
    assert!(list(&app, &token, "/api/brain/memories").await.is_empty());
    assert!(suggestions(&app, &token, "waiting").await.is_empty());

    session(&app, &mut machine, &token, &project, RULE).await;
    http.assert_sent_count(1);
    assert!(suggestions(&app, &token, "waiting").await.is_empty());
    let newest = &list(&app, &token, "/api/decisions?kind=brain.keep").await[0];
    assert_eq!(
        newest["candidates"][0]["rejected"],
        "It waits for your answer, or you said no to it before"
    );
}

#[laravel::test]
async fn asking_to_remember_in_looser_words_is_proposed_the_first_time(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    // A memory of the place already: the writer may say the new one replaces it.
    let old = json!({ "body": "Install packages with npm.", "project_id": project });
    let old = app
        .post("/api/brain/memories")
        .token(&token)
        .json(old)
        .await;
    let old = old.json()["memory"]["id"].clone();
    let replaces = json!({ "keep": true, "sentence": "Install packages with pnpm, never npm.", "kind": "rule",
        "why": "The lockfile is pnpm's.", "relation": "replaces", "note": 1 });
    let _http = client::fake().with(WRITER, writes(replaces));

    let said = "from now on we install packages with pnpm, the lockfile is pnpm's";
    session(&app, &mut machine, &token, &project, said).await;
    let waiting = suggestions(&app, &token, "waiting").await;
    assert_eq!(waiting.len(), 1);
    assert_eq!(waiting[0]["signal"], "remember");
    assert_eq!(waiting[0]["why"], "The lockfile is pnpm's.");
    assert_eq!(waiting[0]["replaces"], "Install packages with npm.");

    // Kept: the old memory says the new sentence, and its history holds the old one.
    let open = list(&app, &token, "/api/decisions?kind=brain.keep&open=true").await;
    answer(&app, &token, &open[0], "keep").await;
    let memories = list(&app, &token, "/api/brain/memories").await;
    assert_eq!(memories.len(), 1);
    assert_eq!(memories[0]["id"], old);
    assert_eq!(
        memories[0]["body"],
        "Install packages with pnpm, never npm."
    );
    assert_eq!(
        memories[0]["history"][0]["body"],
        "Install packages with npm."
    );
}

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
        for _ in 0..100 {
            if !http.sent().is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
        let writer = app.get("/api/brain/writer").token(&token).await.json();
        assert_eq!(writer["failed"], "The writer refused the key.");
        assert!(suggestions(&app, &token, "waiting").await.is_empty());
    }

    // A new key: the turn that waited is looked at right away.
    let _http = client::fake().with(WRITER, writes(lesson("Explain why in comments, not what")));
    let set = json!({ "address": "https://writer.test/v1", "model": "small-one", "key": "sk-test-9876543210" });
    assert_eq!(set_writer(&app, &token, set).await["failed"], Value::Null);
    for _ in 0..100 {
        if !suggestions(&app, &token, "waiting").await.is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    let waiting = suggestions(&app, &token, "waiting").await;
    assert_eq!(waiting[0]["body"], "Explain why in comments, not what.");
    assert_eq!(waiting[0]["signal"], "remember");
}

#[laravel::test]
async fn a_suggestion_nobody_answers_is_taken_back(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    let _http = client::fake().with(WRITER, writes(lesson("Run the linter before every commit")));
    session(&app, &mut machine, &token, &project, RULE).await;
    session(&app, &mut machine, &token, &project, RULE).await;
    assert_eq!(suggestions(&app, &token, "waiting").await.len(), 1);

    db::query!("UPDATE brain_suggestions SET created_at = now() - interval '15 days'")
        .update()
        .await
        .unwrap();
    app::brain::suggest::pass().await.unwrap();
    assert_eq!(suggestions(&app, &token, "expired").await.len(), 1);
    assert!(suggestions(&app, &token, "waiting").await.is_empty());
    let open = list(&app, &token, "/api/decisions?kind=brain.keep&open=true").await;
    assert!(open.is_empty());
    assert!(list(&app, &token, "/api/brain/memories").await.is_empty());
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
async fn a_lesson_is_never_kept_unasked_and_goes_with_its_project(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    let level = |level: &'static str| {
        app.patch("/api/decision-kinds/brain.keep")
            .token(&token)
            .json(json!({ "level": level }))
    };
    level("act").await.assert_unprocessable();

    // Watching: nobody would be asked, so the turn waits and the writer isn't called.
    level("watch").await.assert_ok();
    let http = client::fake().with(WRITER, writes(lesson("Explain why in comments, not what")));
    let mind = "keep in mind that comments here explain why and never what";
    says(&app, &mut machine, &token, &project, mind).await;
    rows(1, false).await;
    app::brain::suggest::pass().await.unwrap();
    http.assert_nothing_sent();

    level("suggest").await.assert_ok();
    app::brain::suggest::pass().await.unwrap();
    assert_eq!(suggestions(&app, &token, "waiting").await.len(), 1);

    // Its project is deleted: the suggestion is taken back, and its question with it.
    db::query!("UPDATE projects SET deleted_at = now() WHERE id = {project}")
        .update()
        .await
        .unwrap();
    app::brain::suggest::pass().await.unwrap();
    assert!(suggestions(&app, &token, "waiting").await.is_empty());
    let open = list(&app, &token, "/api/decisions?kind=brain.keep&open=true").await;
    assert!(open.is_empty());
}

#[laravel::test]
async fn the_writer_is_set_by_the_owner_and_its_key_is_never_shown(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    app.get("/api/brain/writer").await.assert_unauthorized();
    let none = app.get("/api/brain/writer").token(&token).await.json();
    assert_eq!(
        none,
        json!({ "address": "", "model": "", "key_set": false, "daily": 40 })
    );

    for wrong in [
        json!({ "address": "writer.test/v1", "model": "small-one" }),
        json!({ "address": "https://writer.test/v1" }),
        json!({ "address": "https://writer.test/v1", "model": "small-one", "daily": 0 }),
    ] {
        let refused = app.put("/api/brain/writer").token(&token).json(wrong).await;
        refused.assert_unprocessable();
    }

    let set = json!({ "address": "https://writer.test/v1/", "model": " small-one ", "key": "sk-test-0123456789", "daily": 5 });
    let set = set_writer(&app, &token, set).await;
    assert_eq!(
        set,
        json!({ "address": "https://writer.test/v1", "model": "small-one", "key_set": true, "daily": 5 })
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
    assert_eq!(set_writer(&app, &token, other).await["key_set"], false);
    let off = set_writer(&app, &token, json!({})).await;
    assert_eq!(
        off,
        json!({ "address": "", "model": "", "key_set": false, "daily": 5 })
    );
}
