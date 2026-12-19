//! Lore (M4): notes with versions from every device, the 3-way merge of a stale save, search,
//! links, Trash, folders, templates and the today note. Events never carry a body.
#![allow(clippy::unwrap_used)]

use laravel::testing::TestResponse;
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/terminals.rs"]
mod support;
use support::paired;

async fn token(app: &Application) -> String {
    paired(app, app::models::Kind::App).await.0
}

async fn new_note(app: &Application, token: &str, body: Value) -> Value {
    let made = app.post("/api/lore/notes").token(token).json(body).await;
    made.assert_created();
    made.json()
}

/// Each seeded template's id, by title.
async fn template_ids(app: &Application, token: &str) -> std::collections::HashMap<String, Value> {
    let folders = app.get("/api/lore/folders").token(token).await.json();
    let tid = (folders.as_array().unwrap().iter())
        .find(|f| f["kind"] == "templates")
        .unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let templates = app
        .get(format!("/api/lore/notes?folder={tid}"))
        .token(token)
        .await
        .json();
    (templates.as_array().unwrap().iter())
        .map(|n| (n["title"].as_str().unwrap().to_owned(), n["id"].clone()))
        .collect()
}

async fn save(app: &Application, token: &str, id: &Value, body: Value) -> TestResponse {
    let id = id.as_str().unwrap();
    app.patch(format!("/api/lore/notes/{id}"))
        .token(token)
        .json(body)
        .await
}

#[laravel::test]
async fn a_note_is_saved_with_versions_and_events_without_bodies(app: Application) {
    let token = token(&app).await;
    let body = "# Plan\n\n- [x] Finish the [[Release checklist]]\n- [ ] Buy lentils\n  ";
    let note = new_note(&app, &token, json!({ "title": " Plan ", "body": body })).await;
    assert_eq!(note["title"], "Plan");
    assert_eq!(note["body"], body, "a body is kept exactly as sent");
    assert_eq!(note["version"], 1);
    assert_eq!(note["tasks"], json!({ "done": 1, "total": 2 }));
    assert_eq!(note["updated_by"], "Box");
    assert_eq!(note["links_out"], json!([{ "title": "Release checklist" }]));
    assert!(note["id"].as_str().unwrap().starts_with("not_"));

    let saved = save(
        &app,
        &token,
        &note["id"],
        json!({ "base_version": 1, "body": "# Plan\r\nDone.\n" }),
    )
    .await;
    saved
        .assert_ok()
        .assert_json(json!({ "version": 2, "body": "# Plan\nDone.\n", "word_count": 2 }));
    assert!(saved.json().get("merged_from").is_none());
    // Pinning makes no version; a title or body without its base is refused.
    let pinned = save(&app, &token, &note["id"], json!({ "pinned": true })).await;
    pinned
        .assert_ok()
        .assert_json(json!({ "version": 2, "pinned": true }));
    save(&app, &token, &note["id"], json!({ "body": "x" }))
        .await
        .assert_unprocessable();

    let id = note["id"].as_str().unwrap();
    let versions = app
        .get(format!("/api/lore/notes/{id}/versions"))
        .token(&token)
        .await
        .json();
    assert_eq!(versions[0]["n"], 2);
    assert_eq!(versions[0]["kind"], "edited");
    assert_eq!(versions[0]["device"], "Box");
    assert_eq!(versions[1]["kind"], "created");
    let first = app
        .get(format!("/api/lore/notes/{id}/versions/1"))
        .token(&token)
        .await;
    first
        .assert_ok()
        .assert_json(json!({ "n": 1, "body": body }));
    let restored = app
        .post(format!("/api/lore/notes/{id}/versions/1/restore"))
        .token(&token)
        .await;
    restored
        .assert_ok()
        .assert_json(json!({ "version": 3, "body": body }));

    let events = app.get("/api/events").token(&token).await.json();
    let notes: Vec<&Value> = (events.as_array().unwrap().iter())
        .filter(|e| e["subject"] == note["id"])
        .collect();
    let kinds: Vec<&Value> = notes.iter().map(|e| &e["kind"]).collect();
    assert_eq!(
        kinds,
        [
            "note.created",
            "note.updated",
            "note.updated",
            "note.updated"
        ]
    );
    for event in notes {
        assert!(event["data"].get("body").is_none(), "{event}");
        assert_eq!(event["data"]["title"], "Plan");
    }
}

#[laravel::test]
async fn a_stale_save_merges_other_lines_and_hands_back_the_same_lines(app: Application) {
    let token = token(&app).await;
    let base = "# Release\n## Before\n- one\n## What is new\n- two\n";
    let note = new_note(&app, &token, json!({ "title": "Release", "body": base })).await;
    // Another device edits from version 1 first.
    let theirs = "# Release\n## Before\n- one\n## What is new\n- two\n- three\n";
    save(
        &app,
        &token,
        &note["id"],
        json!({ "base_version": 1, "body": theirs }),
    )
    .await
    .assert_ok();
    // This one also edited from version 1, a different line: merged.
    let mine = "# Release\n## Before\n- ONE\n## What is new\n- two\n";
    let merged = save(
        &app,
        &token,
        &note["id"],
        json!({ "base_version": 1, "body": mine }),
    )
    .await;
    merged.assert_ok().assert_json(json!({
        "version": 3,
        "body": "# Release\n## Before\n- ONE\n## What is new\n- two\n- three\n",
        "merged_from": { "version": 2, "device": "Box", "lines": 1, "section": "What is new" },
    }));
    // The same line, edited on both sides from version 3: 409 with both, nothing saved.
    save(&app, &token, &note["id"], json!({ "base_version": 3, "body": "# Release\n## Before\n- 1\n## What is new\n- two\n- three\n" }))
        .await
        .assert_ok();
    let clash = save(&app, &token, &note["id"], json!({ "base_version": 3, "body": "# Release\n## Before\n- uno\n## What is new\n- two\n- three\n" })).await;
    clash.assert_status(409);
    let body = clash.json();
    assert_eq!(body["error"]["code"], "conflict");
    assert_eq!(body["conflict"]["base_version"], 3);
    assert_eq!(body["conflict"]["head"]["version"], 4);
    assert_eq!(
        body["conflict"]["regions"],
        json!([{ "line": 3, "base": "- ONE\n", "head": "- 1\n", "yours": "- uno\n" }])
    );
    let id = note["id"].as_str().unwrap();
    let now = app
        .get(format!("/api/lore/notes/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(now["version"], 4);
    // A base from the future is a plain conflict.
    save(
        &app,
        &token,
        &note["id"],
        json!({ "base_version": 9, "body": "x" }),
    )
    .await
    .assert_status(409);
}

#[laravel::test]
async fn search_links_and_mentions_find_notes(app: Application) {
    let token = token(&app).await;
    let runbook = new_note(&app, &token, json!({ "title": "Rollback runbook", "body": "# Rollback runbook\nRoll back in under five minutes.\n" })).await;
    new_note(&app, &token, json!({ "title": "Harbor deploy", "body": "# Harbor deploy\nIf it fails twice, see [[rollback runbook]].\n" })).await;
    new_note(
        &app,
        &token,
        json!({ "title": "On-call", "body": "# On-call\nRead the Rollback runbook first.\n" }),
    )
    .await;

    let hits = app.get("/api/lore/search?q=minutes").token(&token).await;
    hits.assert_ok();
    let hits = hits.json();
    assert_eq!(hits.as_array().unwrap().len(), 1);
    assert_eq!(hits[0]["note"]["id"], runbook["id"]);
    let snippet = hits[0]["snippet"].as_str().unwrap();
    let [start, end] = [
        hits[0]["ranges"][0][0].as_u64().unwrap() as usize,
        hits[0]["ranges"][0][1].as_u64().unwrap() as usize,
    ];
    assert_eq!(&snippet[start..end], "minutes", "{hits}");
    let fuzzy = app
        .get("/api/lore/search?q=rollbak&titles=true")
        .token(&token)
        .await
        .json();
    assert_eq!(fuzzy[0]["note"]["id"], runbook["id"], "{fuzzy}");
    let none = app
        .get("/api/lore/search?q=zebra")
        .token(&token)
        .await
        .json();
    assert_eq!(none, json!([]));

    let id = runbook["id"].as_str().unwrap();
    let links = app
        .get(format!("/api/lore/notes/{id}/links"))
        .token(&token)
        .await
        .json();
    assert_eq!(links["linked"][0]["note"]["title"], "Harbor deploy");
    assert_eq!(
        links["linked"][0]["snippet"],
        "If it fails twice, see [[rollback runbook]]."
    );
    assert_eq!(links["linked"][0]["ranges"], json!([[23, 43]]));
    assert_eq!(links["mentioned"][0]["note"]["title"], "On-call");
    assert_eq!(links["mentioned"][0]["ranges"], json!([[9, 25]]));
    let note = app
        .get(format!("/api/lore/notes/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(note["linked_count"], 1);
    let deploy = app
        .get("/api/lore/search?q=deploy&titles=true")
        .token(&token)
        .await
        .json();
    assert_eq!(deploy[0]["note"]["title"], "Harbor deploy");
}

#[laravel::test]
async fn trash_restore_and_forever(app: Application) {
    let token = token(&app).await;
    let folder = app
        .post("/api/lore/folders")
        .token(&token)
        .json(json!({ "name": "Ideas" }))
        .await;
    folder.assert_created();
    let folder = folder.json();
    let note = new_note(
        &app,
        &token,
        json!({ "title": "Garden", "folder_id": folder["id"] }),
    )
    .await;
    // Moving out of a folder and back makes no version. "" is no folder too: generated clients
    // drop a null.
    for none in [json!(null), json!("")] {
        let out = save(&app, &token, &note["id"], json!({ "folder_id": none })).await;
        out.assert_ok().assert_json(json!({ "version": 1 }));
        assert!(
            out.json().get("folder_id").is_none(),
            "{none}: {}",
            out.json()
        );
        save(
            &app,
            &token,
            &note["id"],
            json!({ "folder_id": folder["id"] }),
        )
        .await
        .assert_ok()
        .assert_json(json!({ "folder_id": folder["id"], "version": 1 }));
    }
    save(
        &app,
        &token,
        &note["id"],
        json!({ "folder_id": "nfd_gone" }),
    )
    .await
    .assert_unprocessable();
    let id = note["id"].as_str().unwrap();
    app.delete(format!("/api/lore/notes/{id}"))
        .token(&token)
        .await
        .assert_no_content();
    let trash = app
        .get("/api/lore/notes?trashed=true")
        .token(&token)
        .await
        .json();
    assert_eq!(trash[0]["id"], note["id"]);
    assert!(trash[0]["deleted_at"].is_string());
    save(&app, &token, &note["id"], json!({ "pinned": true }))
        .await
        .assert_status(409);
    app.post(format!("/api/lore/notes/{id}/restore"))
        .token(&token)
        .await
        .assert_ok();

    // Deleting the folder trashes its note; its Undo brings both back.
    let fid = folder["id"].as_str().unwrap();
    app.delete(format!("/api/lore/folders/{fid}"))
        .token(&token)
        .await
        .assert_no_content();
    let folders = app.get("/api/lore/folders").token(&token).await.json();
    assert!(
        folders
            .as_array()
            .unwrap()
            .iter()
            .all(|f| f["id"] != folder["id"])
    );
    let back = app
        .post(format!("/api/lore/folders/{fid}/restore"))
        .token(&token)
        .await;
    back.assert_ok()
        .assert_json(json!({ "name": "Ideas", "note_count": 1 }));

    app.delete(format!("/api/lore/trash/{id}"))
        .token(&token)
        .await
        .assert_status(409);
    app.delete(format!("/api/lore/notes/{id}"))
        .token(&token)
        .await
        .assert_no_content();
    app.delete(format!("/api/lore/trash/{id}"))
        .token(&token)
        .await
        .assert_no_content();
    app.get(format!("/api/lore/notes/{id}"))
        .token(&token)
        .await
        .assert_not_found();
    let other = new_note(&app, &token, json!({ "title": "Old" })).await;
    let oid = other["id"].as_str().unwrap();
    app.delete(format!("/api/lore/notes/{oid}"))
        .token(&token)
        .await
        .assert_no_content();
    let emptied = app.delete("/api/lore/trash").token(&token).await;
    emptied.assert_ok().assert_json(json!({ "deleted": 1 }));
    // Daily and Templates stay.
    let daily = (folders.as_array().unwrap().iter())
        .find(|f| f["kind"] == "daily")
        .unwrap();
    let did = daily["id"].as_str().unwrap();
    app.delete(format!("/api/lore/folders/{did}"))
        .token(&token)
        .await
        .assert_status(409);
    app.post("/api/lore/folders")
        .token(&token)
        .json(json!({ "name": "ideas" }))
        .await
        .assert_unprocessable();
}

#[laravel::test]
async fn templates_are_seeded_and_today_is_made_once(app: Application) {
    let token = token(&app).await;
    let folders = app.get("/api/lore/folders").token(&token).await.json();
    let templates = (folders.as_array().unwrap().iter())
        .find(|f| f["kind"] == "templates")
        .unwrap();
    assert_eq!(templates["note_count"], 3);
    let today = app
        .get("/api/lore/today?date=2026-12-19")
        .token(&token)
        .await;
    today
        .assert_ok()
        .assert_json(json!({ "title": "Saturday 19 December", "day": "2026-12-19" }));
    let today = today.json();
    assert!(
        today["body"]
            .as_str()
            .unwrap()
            .starts_with("# Saturday 19 December\n## Plan")
    );
    let again = app
        .get("/api/lore/today?date=2026-12-19")
        .token(&token)
        .await
        .json();
    assert_eq!(again["id"], today["id"]);
    app.get("/api/lore/today?date=2026-02-30")
        .token(&token)
        .await
        .assert_status(400);

    let tid = templates["id"].as_str().unwrap();
    let meeting = app
        .get(format!("/api/lore/notes?folder={tid}&sort=title"))
        .token(&token)
        .await
        .json();
    let meeting = (meeting.as_array().unwrap().iter())
        .find(|n| n["title"] == "Meeting")
        .unwrap();
    let made = new_note(
        &app,
        &token,
        json!({ "title": "Harbor sync", "template_id": meeting["id"] }),
    )
    .await;
    assert!(
        made["body"]
            .as_str()
            .unwrap()
            .starts_with("# Harbor sync\n**When** ")
    );
    let copy = app
        .post(format!(
            "/api/lore/notes/{}/duplicate",
            made["id"].as_str().unwrap()
        ))
        .token(&token)
        .await;
    copy.assert_created()
        .assert_json(json!({ "title": "Harbor sync copy", "version": 1 }));
}

#[laravel::test]
async fn the_boundary_refuses_bad_titles_and_bodies(app: Application) {
    let token = token(&app).await;
    let refused = async |body: Value, field: &str| {
        let answer = app
            .post("/api/lore/notes")
            .token(&token)
            .json(body.clone())
            .await;
        answer.assert_unprocessable();
        assert!(
            answer.json()["error"]["fields"].get(field).is_some(),
            "{field}: {}",
            answer.json()
        );
    };
    refused(json!({ "title": "a [[b" }), "title").await;
    refused(json!({ "title": "a|b" }), "title").await;
    refused(json!({ "title": "a\u{7}b" }), "title").await;
    refused(json!({ "title": "x".repeat(201) }), "title").await;
    refused(json!({ "body": "bell\u{7}" }), "body").await;
    refused(json!({ "body": "x".repeat(1_000_001) }), "body").await;
    refused(json!({ "folder_id": "nfd_nope" }), "folder_id").await;
    refused(json!({ "template_id": "not_nope" }), "template_id").await;
    let tabs = new_note(&app, &token, json!({ "body": "\tcode\n" })).await;
    assert_eq!(tabs["title"], "Untitled");
    assert_eq!(tabs["body"], "\tcode\n");
    app.get("/api/lore/search?q=")
        .token(&token)
        .await
        .assert_status(400);
}

#[laravel::test]
async fn a_snippet_is_the_matched_line(app: Application) {
    let token = token(&app).await;
    // L-8: a snippet is the one matched line, not the title run into the body.
    new_note(&app, &token, json!({ "title": "Lemon pasta", "body": "# Lemon pasta\nBoil the pasta.\nAdd lemon and butter.\n" })).await;
    let hits = app
        .get("/api/lore/search?q=butter")
        .token(&token)
        .await
        .json();
    assert_eq!(hits[0]["snippet"], "Add lemon and butter.", "{hits}");
    assert_eq!(hits[0]["ranges"], json!([[14, 20]]));
}

#[laravel::test]
async fn a_hyphenated_word_or_a_title_only_hit_reads_right(app: Application) {
    let token = token(&app).await;
    // L-18: a hyphenated word doesn't match a title by likeness; a title-only hit shows its title.
    new_note(&app, &token, json!({ "title": "Test one" })).await;
    new_note(
        &app,
        &token,
        json!({ "title": "Token", "body": "line two\nHarbor token: sk-test\n" }),
    )
    .await;
    let hits = app
        .get("/api/lore/search?q=sk-test")
        .token(&token)
        .await
        .json();
    let titles: Vec<&Value> = hits
        .as_array()
        .unwrap()
        .iter()
        .map(|h| &h["note"]["title"])
        .collect();
    assert_eq!(titles, ["Token"], "{hits}");
    assert_eq!(hits[0]["snippet"], "Harbor token: sk-test");
    let hits = app.get("/api/lore/search?q=one").token(&token).await.json();
    assert_eq!(hits[0]["snippet"], "Test one", "{hits}");
}

#[laravel::test]
async fn a_taken_folder_name_is_named_as_it_is(app: Application) {
    let token = token(&app).await;
    // L-19: the refusal names the folder as it is called.
    app.post("/api/lore/folders")
        .token(&token)
        .json(json!({ "name": "Harbor" }))
        .await
        .assert_created();
    let taken = app
        .post("/api/lore/folders")
        .token(&token)
        .json(json!({ "name": "harbor" }))
        .await;
    taken.assert_unprocessable();
    assert_eq!(
        taken.json()["error"]["fields"]["name"][0],
        "Another folder is called Harbor."
    );
}

#[laravel::test]
async fn an_old_today_note_comes_back_as_a_plain_note(app: Application) {
    let token = token(&app).await;
    // L-7: an old today note restored while a newer one holds its day comes back as a plain note.
    let old = app
        .get("/api/lore/today?date=2026-12-19")
        .token(&token)
        .await
        .json();
    let oid = old["id"].as_str().unwrap();
    app.delete(format!("/api/lore/notes/{oid}"))
        .token(&token)
        .await
        .assert_no_content();
    let newer = app
        .get("/api/lore/today?date=2026-12-19")
        .token(&token)
        .await
        .json();
    assert_ne!(newer["id"], old["id"]);
    let back = app
        .post(format!("/api/lore/notes/{oid}/restore"))
        .token(&token)
        .await;
    back.assert_ok();
    assert!(back.json().get("day").is_none(), "{}", back.json());
    let today = app
        .get("/api/lore/today?date=2026-12-19")
        .token(&token)
        .await
        .json();
    assert_eq!(today["id"], newer["id"]);
}

#[laravel::test]
async fn a_template_fills_in_the_clients_date(app: Application) {
    let token = token(&app).await;
    // L-5: a template's {{date}} is the client's date when it sends one.
    let id_of = template_ids(&app, &token).await;
    let meeting = new_note(
        &app,
        &token,
        json!({ "title": "Sync", "template_id": id_of["Meeting"], "date": "2026-12-20" }),
    )
    .await;
    assert!(
        meeting["body"]
            .as_str()
            .unwrap()
            .contains("**When** Sunday 20 December"),
        "{meeting}"
    );
    app.post("/api/lore/notes")
        .token(&token)
        .json(json!({ "template_id": id_of["Meeting"], "date": "2026-13-01" }))
        .await
        .assert_unprocessable();
}

#[laravel::test]
async fn the_daily_template_keeps_its_role_when_renamed(app: Application) {
    let token = token(&app).await;
    // L-33: the Daily template stays the Today note's template when renamed.
    let daily = template_ids(&app, &token).await["Daily"].clone();
    save(
        &app,
        &token,
        &daily,
        json!({ "base_version": 1, "title": "My day", "body": "# {{date}}\n## Mine\n" }),
    )
    .await
    .assert_ok();
    let made = app
        .get("/api/lore/today?date=2026-12-21")
        .token(&token)
        .await
        .json();
    assert_eq!(made["body"], "# Monday 21 December\n## Mine\n");
}
