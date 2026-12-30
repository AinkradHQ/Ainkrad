//! The Brain's suggestions (B3): something the person typed in two sessions, asked to be
//! remembered or corrected the agent with is worded by the writer model and put to them as a
//! `brain.keep` decision. Nothing is saved before they keep it, and what they skipped is not
//! proposed again. The model is the tests' stand-in (`BRAIN_MODEL=words`), the writer a fake.
#![allow(clippy::unwrap_used)]

use laravel::db;
use laravel::http::client;
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/sessions.rs"]
mod sessions;
#[path = "support/suggestions.rs"]
mod suggestions;
use sessions::{said, turn_end, typed};
use suggestions::{
    RULE, WRITER, answer, lesson, list, ready, rows, says, session, suggestions, writes,
};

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
    let id = says(&app, &mut machine, &token, &project, mind).await;
    rows(1, false).await;
    app::brain::suggest::pass().await.unwrap();
    http.assert_nothing_sent();

    level("suggest").await.assert_ok();
    app::brain::suggest::pass().await.unwrap();
    assert_eq!(suggestions(&app, &token, "waiting").await.len(), 1);
    http.assert_sent_count(1);

    // Its project is deleted: the suggestion is taken back, and its question with it. What is
    // typed in its session after that is not sent to the writer.
    db::query!("UPDATE projects SET deleted_at = now() WHERE id = {project}")
        .update()
        .await
        .unwrap();
    let later = "from now on every migration gets a rollback, always";
    said(&mut machine, &id, 3, &[typed(later), turn_end()]).await;
    rows(2, false).await;
    app::brain::suggest::pass().await.unwrap();
    http.assert_sent_count(1);
    assert!(suggestions(&app, &token, "waiting").await.is_empty());
    let open = list(&app, &token, "/api/decisions?kind=brain.keep&open=true").await;
    assert!(open.is_empty());
}

#[laravel::test]
async fn a_lesson_replaces_a_memory_of_its_project_only_and_a_deleted_one_stays_no(
    app: Application,
) {
    let (token, mut machine, project) = ready(&app).await;
    let replaces = |sentence: &str| {
        let mut answer = lesson(sentence);
        answer["relation"] = json!("replaces");
        answer["note"] = json!(1);
        writes(answer)
    };
    let answers = client::sequence()
        .push(replaces("Indent with tabs"))
        .push(replaces("Never deploy on a Friday"));
    let http = client::fake().with(WRITER, answers);
    let add = async |body: Value| {
        let added = app
            .post("/api/brain/memories")
            .token(&token)
            .json(body)
            .await;
        added.assert_created();
        added.json()["memory"]["id"].as_str().unwrap().to_owned()
    };
    let remove = async |id: &str| {
        let path = format!("/api/brain/memories/{id}");
        app.delete(path).token(&token).await.assert_ok();
    };

    // A memory for every project is not rewritten from one of them: the lesson is the project's.
    let everywhere = add(json!({ "body": "Indent with spaces", "kind": "rule" })).await;
    let tabs = "from now on indent with tabs in this repository, never spaces";
    session(&app, &mut machine, &token, &project, tabs).await;
    let waiting = suggestions(&app, &token, "waiting").await;
    assert_eq!(waiting[0]["body"], "Indent with tabs.");
    assert_eq!(waiting[0]["replaces"], Value::Null);
    let open = list(&app, &token, "/api/decisions?kind=brain.keep&open=true").await;
    answer(&app, &token, &open[0], "skip").await;
    remove(&everywhere).await;

    // A memory of the project is replaced in place.
    add(json!({ "body": "Deploy on Fridays", "kind": "rule", "project_id": project })).await;
    let friday = "keep in mind that we never deploy on a friday, whatever the hurry";
    session(&app, &mut machine, &token, &project, friday).await;
    let waiting = suggestions(&app, &token, "waiting").await;
    assert_eq!(waiting[0]["replaces"], "Deploy on Fridays");
    let open = list(&app, &token, "/api/decisions?kind=brain.keep&open=true").await;
    answer(&app, &token, &open[0], "keep").await;
    let memories = list(&app, &token, "/api/brain/memories").await;
    assert_eq!(memories.len(), 1);
    assert_eq!(memories[0]["body"], "Never deploy on a Friday.");

    // The person deletes it: said again, the lesson is not proposed, and costs no call.
    remove(memories[0]["id"].as_str().unwrap()).await;
    session(&app, &mut machine, &token, &project, friday).await;
    http.assert_sent_count(2);
    assert!(suggestions(&app, &token, "waiting").await.is_empty());
}
