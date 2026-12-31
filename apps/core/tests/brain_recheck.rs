//! The Brain keeps its memories correct (B4): a fact about a file an agent changed needs a
//! recheck until the person looks at it, a memory said again counts as stood by, and a lesson
//! that changes a memory for every project is told in its place in its own project only. The
//! model is the tests' stand-in (`BRAIN_MODEL=words`), the writer a fake.
#![allow(clippy::unwrap_used)]

use laravel::http::client;
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/sessions.rs"]
mod sessions;
#[path = "support/suggestions.rs"]
mod suggestions;
use sessions::{said, start, turn_end, typed};
use suggestions::{WRITER, answer, lesson, list, ready, session, suggestions, until, writes};

async fn add(app: &Application, token: &str, body: Value) -> String {
    let added = (app.post("/api/brain/memories").token(token).json(body)).await;
    added.assert_created();
    added.json()["memory"]["id"].as_str().unwrap().to_owned()
}

async fn memory(app: &Application, token: &str, id: &str) -> Value {
    let all = list(app, token, "/api/brain/memories").await;
    all.into_iter().find(|memory| memory["id"] == id).unwrap()
}

/// What a session in `project` is told.
async fn brief(app: &Application, token: &str, project: &str) -> String {
    let told = app
        .get(format!("/api/brain/brief?project={project}"))
        .token(token)
        .await;
    told.assert_ok();
    told.json()["text"].as_str().unwrap().to_owned()
}

/// An agent's call that changes `path` and ends as `status`, as two session rows.
fn edit(call: &str, path: &str, status: &str) -> [Value; 2] {
    let update = |data: Value| json!({ "kind": "acp", "data": data });
    [
        update(
            json!({ "sessionUpdate": "tool_call", "toolCallId": call, "kind": "edit", "title": "Edit", "locations": [] }),
        ),
        update(
            json!({ "sessionUpdate": "tool_call_update", "toolCallId": call, "status": status, "locations": [{ "path": path }] }),
        ),
    ]
}

#[laravel::test]
async fn a_fact_about_a_file_an_agent_changed_needs_a_recheck_until_the_person_looks(
    app: Application,
) {
    let (token, mut machine, project) = ready(&app).await;
    let fact = |body: &str| json!({ "body": body, "kind": "fact", "project_id": project });
    let lockfile = add(&app, &token, fact("The lockfile is `pnpm-lock.yaml`.")).await;
    let config = add(&app, &token, fact("Ports are set in apps/api/config.toml.")).await;
    // A rule is the person's instruction: a changed file doesn't put it in doubt. A fact for
    // every project is about no one repo.
    let rule =
        json!({ "body": "Add a line to CHANGELOG.md after every change.", "project_id": project });
    let rule = add(&app, &token, rule).await;
    let everywhere = json!({ "body": "Releases are listed in CHANGELOG.md.", "kind": "fact" });
    let everywhere = add(&app, &token, everywhere).await;

    let id = start(&app, &mut machine, &token, json!({ "project_id": project })).await;
    let rows = [
        vec![typed("add the package")],
        edit("call_1", "/work/ses_1/demo/pnpm-lock.yaml", "completed").to_vec(),
        edit("call_2", "/work/ses_1/demo/CHANGELOG.md", "completed").to_vec(),
        // One that failed changed nothing, and another file's name ending the same is another file.
        edit("call_3", "/work/ses_1/demo/apps/api/config.toml", "failed").to_vec(),
        edit(
            "call_4",
            "/work/ses_1/demo/apps/web/old-config.toml",
            "completed",
        )
        .to_vec(),
        vec![turn_end()],
    ]
    .concat();
    said(&mut machine, &id, 1, &rows).await;
    until("the fact needs a recheck", async || {
        memory(&app, &token, &lockfile).await["recheck"]["file"] == "pnpm-lock.yaml"
    })
    .await;
    for other in [&config, &rule, &everywhere] {
        assert_eq!(memory(&app, &token, other).await["recheck"], Value::Null);
    }
    // A session is told it with its date, not as a fact.
    let told = brief(&app, &token, &project).await;
    assert!(
        told.contains("(pnpm-lock.yaml was changed on ")
            && told.contains(", after this was noted. Check this still holds before you rely on it.) The lockfile is"),
        "{told}"
    );

    // The person says it still holds.
    let confirm = format!("/api/brain/memories/{lockfile}/confirm");
    let looked = app.post(&confirm).token(&token).await;
    looked.assert_ok();
    assert_eq!(looked.json()["recheck"], Value::Null);
    assert_eq!(looked.json()["confirmed"], 1);
    assert!(
        !brief(&app, &token, &project)
            .await
            .contains("was changed on")
    );

    // Changed again, it needs one again; changing its words is looking at it too.
    let again = [
        vec![typed("and one more")],
        edit("call_5", "/work/ses_1/demo/pnpm-lock.yaml", "completed").to_vec(),
        vec![turn_end()],
    ]
    .concat();
    said(&mut machine, &id, 11, &again).await;
    until("the fact needs a recheck again", async || {
        memory(&app, &token, &lockfile).await["recheck"] != Value::Null
    })
    .await;
    let reworded = app
        .patch(format!("/api/brain/memories/{lockfile}"))
        .token(&token)
        .json(json!({ "body": "The lockfile is pnpm-lock.yaml, made by pnpm 10." }))
        .await;
    reworded.assert_ok();
    assert_eq!(reworded.json()["memory"]["recheck"], Value::Null);
    // Taking the new words back brings the old ones back as they were: in doubt.
    let change = &reworded.json()["change"];
    let undone = app
        .post(format!("/api/brain/changes/{change}/undo"))
        .token(&token)
        .await;
    undone.assert_ok();
    assert_eq!(undone.json()["memory"]["recheck"]["file"], "pnpm-lock.yaml");
    // New words, then the file changes again: taking the words back leaves that recheck.
    app.post(&confirm).token(&token).await.assert_ok();
    let reworded = app
        .patch(format!("/api/brain/memories/{lockfile}"))
        .token(&token)
        .json(json!({ "body": "The lockfile is pnpm-lock.yaml, kept in git." }))
        .await;
    reworded.assert_ok();
    let once_more = [
        vec![typed("and another")],
        edit("call_6", "/work/ses_1/demo/pnpm-lock.yaml", "completed").to_vec(),
        vec![turn_end()],
    ]
    .concat();
    said(&mut machine, &id, 15, &once_more).await;
    until("the reworded fact needs a recheck", async || {
        memory(&app, &token, &lockfile).await["recheck"] != Value::Null
    })
    .await;
    let change = &reworded.json()["change"];
    let undone = app
        .post(format!("/api/brain/changes/{change}/undo"))
        .token(&token)
        .await;
    undone.assert_ok();
    assert_eq!(undone.json()["memory"]["recheck"]["file"], "pnpm-lock.yaml");

    let gone = "/api/brain/memories/mem_none/confirm";
    app.post(gone).token(&token).await.assert_not_found();
}

#[laravel::test]
async fn a_change_from_before_the_person_last_looked_puts_nothing_in_doubt(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    let fact = |body: &str| json!({ "body": body, "kind": "fact", "project_id": project });
    let before = add(&app, &token, fact("Services start from compose.yaml.")).await;
    let looked = add(&app, &token, fact("The Makefile wraps compose.yaml.")).await;
    let id = start(&app, &mut machine, &token, json!({ "project_id": project })).await;

    // The agent changes the file, and while the turn still runs the person writes a fact about
    // it and says another still holds: both are from after the change.
    let rows = [
        vec![typed("move the database up")],
        edit("call_1", "/work/ses_1/demo/compose.yaml", "completed").to_vec(),
    ]
    .concat();
    said(&mut machine, &id, 1, &rows).await;
    let after = add(
        &app,
        &token,
        fact("compose.yaml starts the database first."),
    )
    .await;
    let confirm = format!("/api/brain/memories/{looked}/confirm");
    app.post(&confirm).token(&token).await.assert_ok();
    said(&mut machine, &id, 4, &[turn_end()]).await;

    until("the older fact needs a recheck", async || {
        memory(&app, &token, &before).await["recheck"]["file"] == "compose.yaml"
    })
    .await;
    for newer in [&after, &looked] {
        assert_eq!(memory(&app, &token, newer).await["recheck"], Value::Null);
    }
    // A file named without a dot is still a file: the Makefile's change is seen.
    let again = [
        vec![typed("add a target")],
        edit("call_2", "/work/ses_1/demo/Makefile", "completed").to_vec(),
        vec![turn_end()],
    ]
    .concat();
    said(&mut machine, &id, 5, &again).await;
    until("the fact about the Makefile needs a recheck", async || {
        memory(&app, &token, &looked).await["recheck"]["file"] == "Makefile"
    })
    .await;
}

#[laravel::test]
async fn a_memory_said_again_counts_as_stood_by_and_stays_in_doubt(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    let kept = json!({ "body": "The linter runs before every commit, by the rules in lint.toml.", "kind": "fact", "project_id": project });
    let kept = add(&app, &token, kept).await;
    let id = start(&app, &mut machine, &token, json!({ "project_id": project })).await;
    let rows = [
        vec![typed("sort the linter's rules")],
        edit("call_1", "/work/ses_1/demo/lint.toml", "completed").to_vec(),
        vec![turn_end()],
    ]
    .concat();
    said(&mut machine, &id, 1, &rows).await;
    until("the fact needs a recheck", async || {
        memory(&app, &token, &kept).await["recheck"] != Value::Null
    })
    .await;

    let mut same = lesson("Run the linter before each commit");
    same["relation"] = json!("same");
    same["note"] = json!(1);
    let _http = client::fake().with(WRITER, writes(same));
    let mind = "keep in mind that we always run the linter before every commit here";
    session(&app, &mut machine, &token, &project, mind).await;
    assert!(suggestions(&app, &token, "waiting").await.is_empty());
    // Said again is stood by, but only looking at the memory itself ends its recheck.
    let kept = memory(&app, &token, &kept).await;
    assert_eq!(kept["confirmed"], 1);
    assert_eq!(kept["recheck"]["file"], "lint.toml");
}

#[laravel::test]
async fn a_lesson_that_changes_a_memory_for_every_project_is_told_in_its_place_there(
    app: Application,
) {
    let (token, mut machine, project) = ready(&app).await;
    let everywhere = json!({ "body": "Indent with spaces.", "kind": "rule" });
    let everywhere = add(&app, &token, everywhere).await;
    let mut tabs = lesson("Indent with tabs");
    tabs["relation"] = json!("replaces");
    tabs["note"] = json!(1);
    let _http = client::fake().with(WRITER, writes(tabs));

    let said = "from now on indent with tabs in this repository, never spaces";
    session(&app, &mut machine, &token, &project, said).await;
    let waiting = suggestions(&app, &token, "waiting").await;
    assert_eq!(waiting[0]["instead_of"], "Indent with spaces.");
    assert_eq!(waiting[0]["replaces"], Value::Null);
    let open = list(&app, &token, "/api/decisions?kind=brain.keep&open=true").await;
    answer(&app, &token, &open[0], "keep").await;

    // Both are kept: the project's sessions are told the lesson, every other one the old rule.
    let memories = list(&app, &token, "/api/brain/memories").await;
    assert_eq!(memories.len(), 2);
    let lesson = (memories.iter()).find(|memory| memory["id"] != everywhere);
    assert_eq!(lesson.unwrap()["instead_of"], "Indent with spaces.");
    let here = brief(&app, &token, &project).await;
    assert!(here.contains("Indent with tabs.") && !here.contains("Indent with spaces."));
    let elsewhere = brief(&app, &token, "").await;
    assert!(elsewhere.contains("Indent with spaces.") && !elsewhere.contains("Indent with tabs."));

    // Without the lesson, the project is told the rule for every project again.
    let lesson = lesson.unwrap()["id"].as_str().unwrap();
    let path = format!("/api/brain/memories/{lesson}");
    app.delete(path).token(&token).await.assert_ok();
    assert!(
        brief(&app, &token, &project)
            .await
            .contains("Indent with spaces.")
    );
}
