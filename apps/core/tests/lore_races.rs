//! Lore under concurrent requests: saves from one base, today's note and the first seed.
#![allow(clippy::unwrap_used)]

use std::future::IntoFuture;

use futures_util::future::join;
use laravel::testing::prelude::*;

#[path = "support/lore.rs"]
mod lore;
#[path = "support/terminals.rs"]
mod terminals;
use lore::{new_note, save, token};

#[laravel::test]
async fn two_saves_from_one_base_at_once_both_land(app: Application) {
    let token = token(&app).await;
    let note = new_note(
        &app,
        &token,
        json!({ "title": "Race", "body": "a\nb\nc\n" }),
    )
    .await;
    let (one, two) = join(
        save(
            &app,
            &token,
            &note["id"],
            json!({ "base_version": 1, "body": "A\nb\nc\n" }),
        ),
        save(
            &app,
            &token,
            &note["id"],
            json!({ "base_version": 1, "body": "a\nb\nC\n" }),
        ),
    )
    .await;
    one.assert_ok();
    two.assert_ok();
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
async fn two_todays_at_once_make_one_note(app: Application) {
    let token = token(&app).await;
    let today = || app.get("/api/lore/today?date=2026-12-19").token(&token);
    let (one, two) = join(today().into_future(), today().into_future()).await;
    one.assert_ok();
    two.assert_ok();
    assert_eq!(one.json()["id"], two.json()["id"]);
    let notes = app.get("/api/lore/notes").token(&token).await.json();
    let days = (notes.as_array().unwrap().iter())
        .filter(|n| n["day"] == "2026-12-19")
        .count();
    assert_eq!(days, 1);
}

#[laravel::test]
async fn a_parallel_first_seed_seeds_once(app: Application) {
    let token = token(&app).await;
    let (folders, notes) = join(
        app.get("/api/lore/folders").token(&token).into_future(),
        app.get("/api/lore/notes").token(&token).into_future(),
    )
    .await;
    folders.assert_ok();
    notes.assert_ok();
    let folders = app.get("/api/lore/folders").token(&token).await.json();
    let kinds: Vec<_> = (folders.as_array().unwrap().iter())
        .filter_map(|f| f["kind"].as_str())
        .collect();
    assert_eq!(kinds, ["daily", "templates"]);
    let notes = app.get("/api/lore/notes").token(&token).await.json();
    assert_eq!(notes.as_array().unwrap().len(), 3, "{notes}");
}
