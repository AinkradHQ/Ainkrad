//! The Brain's record (B1): a machine streams a session's rows; when a turn ends Core indexes
//! what was said, and the app, the CLI and the session's own search tool find it.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use ainkrad_protocol::link::Down;
use app::models::Kind;
use laravel::db::{self, col};
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/sessions.rs"]
mod sessions;
use sessions::{Socket, linked, next, paired, start, up};

fn chunk(text: &str) -> Value {
    json!({ "kind": "acp", "data": { "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": text } } })
}

fn typed(text: &str) -> Value {
    json!({ "kind": "user", "data": { "text": text } })
}

fn turn_end() -> Value {
    json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn" } })
}

/// Streams `rows` as the session's next rows, from `first`, and reads Core's ack.
async fn said(machine: &mut Socket, session: &str, first: u64, rows: &[Value]) {
    let events: Vec<Value> = (rows.iter().zip(first..))
        .map(|(row, seq)| json!({ "seq": seq, "at": "2026-12-05T10:00:00Z", "kind": row["kind"], "data": row["data"] }))
        .collect();
    up(
        machine,
        json!({ "t": "session.events", "session_id": session, "events": events }),
    )
    .await;
    assert!(matches!(next(machine).await, Down::Ack(_)));
}

async fn search(app: &Application, token: &str, query: &str) -> Vec<Value> {
    let found = app
        .get(format!("/api/brain/record?{query}"))
        .token(token)
        .await;
    found.assert_ok();
    found.json().as_array().unwrap().clone()
}

/// The search's hits once there are some: a turn is indexed just after its rows are acked.
async fn found(app: &Application, token: &str, query: &str) -> Vec<Value> {
    for _ in 0..100 {
        let hits = search(app, token, query).await;
        if !hits.is_empty() {
            return hits;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("nothing found for {query}");
}

#[laravel::test]
async fn a_finished_turn_is_found_by_what_was_said(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({})).await;

    let turn = [
        typed("Use pnpm in this repo, never npm"),
        chunk("Understood, switching to pn"),
        chunk("pm for the install."),
    ];
    said(&mut machine, &id, 1, &turn).await;
    // The turn hasn't ended: nothing of it is in the record yet.
    assert_eq!(search(&app, &token, "q=pnpm").await, Vec::<Value>::new());

    said(&mut machine, &id, 4, &[turn_end()]).await;
    let hits = found(&app, &token, "q=pnpm").await;
    // The person's own words come first, then the agent's message with its chunks joined.
    let origins: Vec<&str> = hits.iter().map(|h| h["origin"].as_str().unwrap()).collect();
    assert_eq!(origins, ["typed", "agent"]);
    assert_eq!(hits[0]["session_id"], id.as_str());
    assert_eq!(hits[0]["seq"], 1);
    assert_eq!(hits[0]["snippet"], "Use pnpm in this repo, never npm");
    assert_eq!(hits[0]["ranges"], json!([[4, 8]]));
    assert_eq!(
        hits[1]["snippet"],
        "Understood, switching to pnpm for the install."
    );

    let project = hits[0]["project_id"].as_str().unwrap();
    let here = search(&app, &token, &format!("q=pnpm&project={project}")).await;
    assert_eq!(here.len(), 2);
    let elsewhere = search(&app, &token, "q=pnpm&project=prj_other").await;
    assert_eq!(elsewhere, Vec::<Value>::new());

    app.get("/api/brain/record")
        .token(&token)
        .await
        .assert_status(400);
}

#[laravel::test]
async fn a_session_searches_its_own_project_unless_it_asks_for_everywhere(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let first = start(&app, &mut machine, &token, json!({})).await;
    let second = start(&app, &mut machine, &token, json!({})).await;
    let turn = [typed("Deploys go through the staging box"), turn_end()];
    said(&mut machine, &first, 1, &turn).await;
    found(&app, &token, "q=staging").await;

    let ask = async |session: &str, query: &str| {
        app.get(format!("/api/runner/brain/record?{query}"))
            .token(&runner_token)
            .header("x-ainkrad-session", session)
            .await
    };
    assert_eq!(
        ask(&first, "q=staging").await.json()[0]["session_id"],
        first.as_str()
    );
    // The second session is in another project.
    assert_eq!(ask(&second, "q=staging").await.json(), json!([]));
    let everywhere = ask(&second, "q=staging&everywhere=true").await.json();
    assert_eq!(everywhere[0]["session_id"], first.as_str());
    // Only a session of this machine may search.
    ask("ses_unknown", "q=staging").await.assert_forbidden();
    app.get("/api/runner/brain/record?q=staging")
        .token(&token)
        .await
        .assert_unauthorized();
}

#[laravel::test]
async fn a_deleted_session_leaves_the_record_and_catch_up_fills_it_again(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({})).await;
    let ended = json!({ "kind": "state", "data": { "state": "ended" } });
    said(
        &mut machine,
        &id,
        1,
        &[typed("Rotate the signing key"), ended],
    )
    .await;
    found(&app, &token, "q=signing").await;

    // Sessions from before the record existed, or whose indexing failed, are caught up.
    db::table("brain_record")
        .filter(col("session_id").eq(id.as_str()))
        .delete()
        .await
        .unwrap();
    assert_eq!(search(&app, &token, "q=signing").await, Vec::<Value>::new());
    app::brain::record::catch_up().await.unwrap();
    assert_eq!(search(&app, &token, "q=signing").await.len(), 1);
    // A second pass adds nothing.
    app::brain::record::catch_up().await.unwrap();
    assert_eq!(search(&app, &token, "q=signing").await.len(), 1);

    let path = format!("/api/sessions/{id}");
    app.delete(&path).token(&token).await.assert_no_content();
    assert_eq!(search(&app, &token, "q=signing").await, Vec::<Value>::new());
    app.post(format!("{path}/restore"))
        .token(&token)
        .await
        .assert_ok();
    assert_eq!(search(&app, &token, "q=signing").await.len(), 1);
}
