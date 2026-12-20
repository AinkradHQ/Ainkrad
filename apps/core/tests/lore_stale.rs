//! Lore from stale state, one request after another: two saves from one base, today's note asked
//! twice, and the seed run twice. Each test runs in one transaction on one connection, so these
//! can't race; the real races (two devices at once) are in `scripts/commands/e2e.sh` step 12.
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;

#[path = "support/lore.rs"]
mod lore;
#[path = "support/terminals.rs"]
mod terminals;
use lore::{new_note, save, token};

#[laravel::test]
async fn two_saves_from_one_base_both_land(app: Application) {
    let token = token(&app).await;
    let note = new_note(
        &app,
        &token,
        json!({ "title": "Stale", "body": "a\nb\nc\n" }),
    )
    .await;
    save(
        &app,
        &token,
        &note["id"],
        json!({ "base_version": 1, "body": "A\nb\nc\n" }),
    )
    .await
    .assert_ok();
    save(
        &app,
        &token,
        &note["id"],
        json!({ "base_version": 1, "body": "a\nb\nC\n" }),
    )
    .await
    .assert_ok();
    let id = note["id"].as_str().unwrap();
    let now = app
        .get(format!("/api/lore/notes/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(
        (now["version"].clone(), now["body"].clone()),
        (json!(3), json!("A\nb\nC\n"))
    );
}

#[laravel::test]
async fn today_asked_twice_is_one_note(app: Application) {
    let token = token(&app).await;
    let today = async || {
        let answer = app
            .get("/api/lore/today?date=2026-12-19")
            .token(&token)
            .await;
        answer.assert_ok();
        answer.json()["id"].clone()
    };
    assert_eq!(today().await, today().await);
    let notes = app.get("/api/lore/notes").token(&token).await.json();
    let days = (notes.as_array().unwrap().iter())
        .filter(|n| n["day"] == "2026-12-19")
        .count();
    assert_eq!(days, 1);
}

#[laravel::test]
async fn the_seed_run_twice_seeds_once(app: Application) {
    let token = token(&app).await;
    app.get("/api/lore/folders").token(&token).await.assert_ok();
    app.get("/api/lore/notes").token(&token).await.assert_ok();
    let folders = app.get("/api/lore/folders").token(&token).await.json();
    let kinds: Vec<_> = (folders.as_array().unwrap().iter())
        .filter_map(|f| f["kind"].as_str())
        .collect();
    assert_eq!(kinds, ["daily", "templates"]);
    let notes = app.get("/api/lore/notes").token(&token).await.json();
    assert_eq!(notes.as_array().unwrap().len(), 3, "{notes}");
}
