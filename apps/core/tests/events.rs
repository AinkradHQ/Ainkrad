//! The event log (E2-3): written in the change's transaction, paged by cursor, followed live.
//! Seqs keep counting across tests (a rollback doesn't reset them), so tests compare seqs
//! with ones they read, never with fixed numbers.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use ainkrad_protocol::api::Event;
use app::event_log;
use futures_util::{Stream, StreamExt};
use laravel::db;
use laravel::testing::prelude::*;

async fn app_token(app: &Application) -> String {
    let code = app::pairing::issue_code(app::models::Kind::App, None)
        .await
        .unwrap()
        .0;
    let response = app
        .post("/api/pair/claim")
        .json(json!({ "code": code, "name": "Laptop", "kind": "app", "platform": "macos-arm64" }))
        .await;
    response.json()["token"].as_str().unwrap().to_owned()
}

async fn made(subject: &str) -> i64 {
    event_log::append("test.made", subject, json!({}))
        .await
        .unwrap()
}

/// The stream's next event, failing the test after 5 s.
async fn next(follow: &mut (impl Stream<Item = laravel::Result<Event>> + Unpin)) -> Event {
    tokio::time::timeout(Duration::from_secs(5), follow.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap()
}

#[laravel::test]
async fn an_event_rolls_back_with_its_change(app: Application) {
    let _ = &app;
    let failed: laravel::Result<()> = db::transaction(async |_| {
        made("x").await;
        Err(laravel::Error::msg("the change failed"))
    })
    .await;
    assert!(failed.is_err());
    assert!(event_log::page(0, 10).await.unwrap().is_empty());
}

#[laravel::test]
async fn pairing_and_revoking_are_events_paged_by_cursor(app: Application) {
    let token = app_token(&app).await;
    let events = app.get("/api/events").token(&token).await;
    events.assert_ok().assert_json_count(1).assert_json(
        json!([{ "kind": "device.created", "data": { "name": "Laptop", "kind": "app" } }]),
    );
    let first = events.json()[0]["seq"].as_i64().unwrap();

    let other = app_token(&app).await;
    let other_id = app.get("/api/me").token(&other).await.json()["device"]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    app.patch(format!("/api/devices/{other_id}"))
        .token(&token)
        .json(json!({ "name": "Studio" }))
        .await
        .assert_ok();
    app.delete(format!("/api/devices/{other_id}"))
        .token(&token)
        .await
        .assert_status(204);

    let later = app
        .get(format!("/api/events?after={first}"))
        .token(&token)
        .await;
    later.assert_json(json!([
        { "kind": "device.created" },
        { "kind": "device.updated", "subject": other_id, "data": { "name": "Studio" } },
        { "kind": "device.revoked", "subject": other_id },
    ]));
    let seqs: Vec<i64> = later
        .json()
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["seq"].as_i64().unwrap())
        .collect();
    assert!(first < seqs[0] && seqs[0] < seqs[1] && seqs[1] < seqs[2]);
    app.get(format!("/api/events?after={first}&limit=1"))
        .token(&token)
        .await
        .assert_json_count(1);
}

#[laravel::test]
async fn a_cursor_past_the_log_or_pruned_away_is_gone(app: Application) {
    let token = app_token(&app).await;
    let first = made("1").await;
    made("2").await;
    let newest = made("3").await;

    let future = format!("{}", newest + 50);
    app.get(format!("/api/events?after={future}"))
        .token(&token)
        .await
        .assert_status(410)
        .assert_json(json!({ "error": { "code": "cursor_expired" } }));
    app.get("/api/events/stream")
        .token(&token)
        .header("last-event-id", &future)
        .await
        .assert_status(410);

    // Prune everything up to `first`: a cursor right before the oldest kept is still fine.
    db::query!("DELETE FROM events WHERE seq <= {first}")
        .delete()
        .await
        .unwrap();
    app.get("/api/events?after=0")
        .token(&token)
        .await
        .assert_ok()
        .assert_json_count(2);
    app.get(format!("/api/events?after={first}"))
        .token(&token)
        .await
        .assert_ok()
        .assert_json_count(2);
    app.get(format!("/api/events?after={}", first - 1))
        .token(&token)
        .await
        .assert_status(410);
}

#[laravel::test]
async fn following_resumes_after_a_cursor_then_wakes_on_new_events(app: Application) {
    let _ = &app;
    let first = made("1").await;
    let second = made("2").await;
    let third = made("3").await;

    let mut follow = std::pin::pin!(event_log::follow(first));
    assert_eq!(next(&mut follow).await.seq, second);
    assert_eq!(next(&mut follow).await.seq, third);

    // Nothing new: the stream waits, then wakes for a committed event.
    assert!(
        tokio::time::timeout(Duration::from_millis(200), follow.next())
            .await
            .is_err()
    );
    let fourth = db::transaction(async |_| Ok(made("4").await))
        .await
        .unwrap();
    assert_eq!(next(&mut follow).await.seq, fourth);
}

#[laravel::test]
async fn pruning_keeps_the_newest_ten_thousand_however_old(app: Application) {
    let at = laravel::now().timestamp();
    db::query!(
        "INSERT INTO events (at, kind, subject, data) SELECT {at}, 'test.made', n::text, '{{}}'::jsonb FROM generate_series(1, 10005) n"
    )
    .insert()
    .await
    .unwrap();
    let oldest = event_log::page(0, 1).await.unwrap()[0].seq;

    event_log::prune().await.unwrap();
    assert_eq!(
        event_log::page(0, 1).await.unwrap()[0].seq,
        oldest,
        "nothing is 7 days old yet"
    );

    app.travel(8.days());
    event_log::prune().await.unwrap();
    let left = db::query!("SELECT COUNT(*) FROM events")
        .scalar::<i64>()
        .await
        .unwrap();
    assert_eq!(left, Some(10_000));
    assert_eq!(event_log::page(0, 1).await.unwrap()[0].seq, oldest + 5);
}
