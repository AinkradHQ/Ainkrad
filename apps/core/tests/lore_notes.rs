//! Lore notes: saving with versions per device, the 3-way merge of a stale save, and the
//! boundary. Events never carry a body.
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/lore.rs"]
mod lore;
#[path = "support/terminals.rs"]
mod terminals;
use lore::{new_note, save, token};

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
async fn both_renaming_from_a_stale_base_is_a_title_conflict(app: Application) {
    let token = token(&app).await;
    let note = new_note(&app, &token, json!({ "title": "Plan", "body": "x\n" })).await;
    save(
        &app,
        &token,
        &note["id"],
        json!({ "base_version": 1, "title": "Plan A" }),
    )
    .await
    .assert_ok();
    // The same rename is no clash.
    save(
        &app,
        &token,
        &note["id"],
        json!({ "base_version": 1, "title": "Plan A" }),
    )
    .await
    .assert_ok();
    let clash = save(
        &app,
        &token,
        &note["id"],
        json!({ "base_version": 1, "title": "Plan B" }),
    )
    .await;
    clash.assert_status(409);
    let body = clash.json();
    assert_eq!(
        body["conflict"]["title"],
        json!({ "base": "Plan", "head": "Plan A", "yours": "Plan B" })
    );
    assert_eq!(body["conflict"]["regions"], json!([]));
    let id = note["id"].as_str().unwrap();
    let now = app
        .get(format!("/api/lore/notes/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(now["title"], "Plan A");
}

/// A body of unique words larger than a tsvector holds still saves, and its start is found.
#[laravel::test]
async fn a_megabyte_of_unique_words_saves_and_is_found(app: Application) {
    let token = token(&app).await;
    let body: String = (0..99_000).map(|i| format!("zq{i:06}x ")).collect();
    assert!(body.len() > 900_000 && body.len() <= 1_000_000);
    let note = new_note(&app, &token, json!({ "title": "Words", "body": body })).await;
    let hits = app
        .get("/api/lore/search?q=zq000042x")
        .token(&token)
        .await
        .json();
    assert_eq!(hits[0]["note"]["id"], note["id"], "{hits}");
}

/// A full rewrite of a megabyte note saves fast, and a stale rewrite on top comes back whole
/// as one region instead of being diffed for minutes under the note's lock.
#[laravel::test]
async fn a_stale_megabyte_rewrite_is_bounded(app: Application) {
    let token = token(&app).await;
    let lines = |tag: &str| -> String {
        (0..20_000)
            .map(|i| format!("{tag} line {i} of a long note, with words\n"))
            .collect()
    };
    let started = std::time::Instant::now();
    let note = new_note(&app, &token, json!({ "title": "Big", "body": lines("b") })).await;
    save(
        &app,
        &token,
        &note["id"],
        json!({ "base_version": 1, "body": lines("h") }),
    )
    .await
    .assert_ok();
    let clash = save(
        &app,
        &token,
        &note["id"],
        json!({ "base_version": 1, "body": lines("y") }),
    )
    .await;
    clash.assert_status(409);
    let regions = clash.json()["conflict"]["regions"].clone();
    assert_eq!(regions.as_array().unwrap().len(), 1);
    // The whole note: the texts are in head.body and yours, not repeated in the region.
    assert_eq!(
        regions[0],
        json!({ "line": 1, "base": "", "head": "", "yours": "" })
    );
    assert_eq!(clash.json()["conflict"]["yours"], lines("y"));
    let took = started.elapsed();
    assert!(took < std::time::Duration::from_secs(30), "took {took:?}");
}
