//! Shared by the Lore tests: a paired app, and notes made and saved through the API.
#![allow(clippy::unwrap_used, dead_code)]

use std::collections::HashMap;

use laravel::testing::TestResponse;
use laravel::testing::prelude::*;
use serde_json::Value;

use super::terminals::paired;

pub async fn token(app: &Application) -> String {
    paired(app, app::models::Kind::App).await.0
}

pub async fn new_note(app: &Application, token: &str, body: Value) -> Value {
    let made = app.post("/api/lore/notes").token(token).json(body).await;
    made.assert_created();
    made.json()
}

/// Each seeded template's id, by title.
pub async fn template_ids(app: &Application, token: &str) -> HashMap<String, Value> {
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

pub async fn save(app: &Application, token: &str, id: &Value, body: Value) -> TestResponse {
    let id = id.as_str().unwrap();
    app.patch(format!("/api/lore/notes/{id}"))
        .token(token)
        .json(body)
        .await
}
