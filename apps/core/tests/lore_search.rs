//! Lore search, snippets, links and mentions.
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/lore.rs"]
mod lore;
#[path = "support/terminals.rs"]
mod terminals;
use lore::{new_note, token};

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
