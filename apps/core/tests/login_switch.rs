//! Auto-switch (M2 E3-7 C6): an agent's refusal marks its account limited or expired, and the
//! session moves to the agent's next usable account; a pinned one stays and is told so. Against
//! a linked fake machine.
#![allow(clippy::unwrap_used)]

#[path = "support/sessions.rs"]
mod support;

use std::time::Duration;

use ainkrad_protocol::link::Down;
use laravel::testing::prelude::*;
use serde_json::Value;
use support::*;

/// The machine reports a turn the agent refused with `error`; returns Core's next frame after the ack.
async fn refused(machine: &mut Socket, id: &str, seq: u64, error: &str, login: &str) -> Down {
    let row = json!({ "seq": seq, "at": "2026-12-14T10:00:00Z", "kind": "turn_end", "data": { "stop_reason": "error", "error": error, "login_id": login } });
    up(
        machine,
        json!({ "t": "session.events", "session_id": id, "events": [row] }),
    )
    .await;
    assert!(matches!(next(machine).await, Down::Ack(_)));
    next(machine).await
}

/// The newest `login.switched` event's data.
async fn last_switch(app: &Application, token: &str) -> Value {
    let events = app.get("/api/events").token(token).await.json();
    (events.as_array().unwrap().iter().rev())
        .find(|e| e["kind"] == "login.switched")
        .map(|e| e["data"].clone())
        .unwrap()
}

const LIMIT: &str = r#"Internal error {"message":"You've hit your usage limit. Try again in 2 hours.","codexErrorInfo":"usageLimitExceeded"}"#;

#[laravel::test]
async fn a_limit_moves_the_session_to_the_next_account(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let first = account(&app, &token, "first@example.com").await;
    let second = account(&app, &token, "second@example.com").await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({ "runner_id": runner })).await;

    let Down::SessionLogin {
        session_id,
        login,
        note,
    } = refused(&mut machine, &id, 1, LIMIT, &first).await
    else {
        panic!("no switch")
    };
    assert_eq!(session_id.as_str(), id);
    let login = login.unwrap();
    assert_eq!(login.id.unwrap().as_str(), second);
    assert_eq!(
        login.env["CLAUDE_CODE_OAUTH_TOKEN"],
        "token-second@example.com"
    );
    assert_eq!(
        note,
        "first@example.com hit its usage limit. Switched to second@example.com."
    );

    // The switch is a recorded decision, and the rules agree with the code before them.
    let decisions = app
        .get("/api/decisions?kind=session.account")
        .token(&token)
        .await
        .json();
    let switched = &decisions[0];
    assert_eq!(
        (
            &switched["subject"],
            &switched["chosen"],
            &switched["agrees"]
        ),
        (&json!(id), &json!(second), &json!(true))
    );
    assert_eq!(switched["candidates"][0]["rejected"], "It was just refused");
    // A new session passes over the limited account, again in agreement.
    start(&app, &mut machine, &token, json!({ "runner_id": runner })).await;
    let decisions = app
        .get("/api/decisions?kind=session.account")
        .token(&token)
        .await
        .json();
    assert_eq!(
        (&decisions[0]["chosen"], &decisions[0]["agrees"]),
        (&json!(second), &json!(true))
    );
    assert_eq!(
        decisions[0]["candidates"][0]["rejected"],
        "It is at its usage limit"
    );

    let accounts = app.get("/api/logins").token(&token).await.json();
    assert_eq!(accounts[0]["state"], "limited");
    let until: laravel::time::Timestamp = accounts[0]["limited_until"]
        .as_str()
        .unwrap()
        .parse()
        .unwrap();
    let hours = (until.as_second() - laravel::time::Timestamp::now().as_second()) as f64 / 3600.0;
    assert!((1.9..2.1).contains(&hours), "{hours}");
    assert_eq!(accounts[1]["state"], "ready");
    app.get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .assert_json(json!({ "login_id": second }));
    // It stopped without doing the work: it waits blocked, never "ready to review".
    let session = app
        .get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(
        (&session["state"], &session["needs"]["kind"]),
        (&json!("waiting"), &json!("blocked"))
    );
    let events = app.get("/api/events").token(&token).await.json();
    let switched: Vec<_> = (events.as_array().unwrap().iter())
        .filter(|e| e["kind"] == "login.switched")
        .map(|e| e["data"].clone())
        .collect();
    assert_eq!(
        switched,
        [
            json!({ "session_id": id, "agent": "claude", "from": first, "to": second, "reason": "limit", "pinned": false })
        ]
    );

    // A new session starts on the second; when it is refused as well, nothing is left.
    let other = start(&app, &mut machine, &token, json!({ "runner_id": runner })).await;
    let Down::SessionLogin { login, note, .. } =
        refused(&mut machine, &other, 1, "Authentication required", &second).await
    else {
        panic!("no note")
    };
    assert!(login.is_none());
    assert_eq!(
        note,
        "second@example.com was refused: add it again, and no other account of this agent is ready."
    );
    let accounts = app.get("/api/logins").token(&token).await.json();
    assert_eq!(
        (accounts[1]["state"].as_str(), &accounts[1]["limited_until"]),
        (Some("expired"), &Value::Null)
    );
    // Apps toast that none was left.
    assert_eq!(
        last_switch(&app, &token).await,
        json!({ "session_id": other, "agent": "claude", "from": second, "to": null, "reason": "expired", "pinned": false })
    );
}

#[laravel::test]
async fn a_pinned_session_stays_and_other_failures_change_nothing(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let first = account(&app, &token, "first@example.com").await;
    account(&app, &token, "second@example.com").await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(
        &app,
        &mut machine,
        &token,
        json!({ "runner_id": runner, "login_id": first }),
    )
    .await;

    // A refusal that isn't about the account: no frame follows the ack.
    let row = json!({ "seq": 1, "at": "2026-12-14T10:00:00Z", "kind": "turn_end", "data": { "stop_reason": "error", "error": "Internal error" } });
    up(
        &mut machine,
        json!({ "t": "session.events", "session_id": id, "events": [row] }),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));
    assert_eq!(
        app.get("/api/logins").token(&token).await.json()[0]["state"],
        "ready"
    );

    let Down::SessionLogin { login, note, .. } = refused(&mut machine, &id, 2, LIMIT, &first).await
    else {
        panic!("no note")
    };
    assert!(login.is_none());
    assert_eq!(
        note,
        "first@example.com hit its usage limit. This AI Session stays on it, as it was pinned."
    );
    assert_eq!(
        last_switch(&app, &token).await,
        json!({ "session_id": id, "agent": "claude", "from": first, "to": null, "reason": "limit", "pinned": true })
    );
    app.get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .assert_json(json!({ "login_id": first }));
}

#[laravel::test]
async fn only_the_agents_own_refusals_mark_an_account(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let first = account(&app, &token, "first@example.com").await;
    account(&app, &token, "second@example.com").await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({ "runner_id": runner })).await;
    let state = async || app.get("/api/logins").token(&token).await.json()[0]["state"].clone();

    // A git failure (no account named): the account stays ready, and nothing is sent.
    let git = json!({ "seq": 1, "at": "2026-12-14T10:00:00Z", "kind": "state", "data": { "state": "failed",
        "error": "fatal: unable to access 'https://github.com/example/demo.git/': The requested URL returned error: 401" } });
    up(
        &mut machine,
        json!({ "t": "session.events", "session_id": id, "events": [git] }),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));
    // An untagged refusal-looking turn end is ignored too.
    let untagged = json!({ "seq": 2, "at": "2026-12-14T10:00:00Z", "kind": "turn_end", "data": { "stop_reason": "error", "error": LIMIT } });
    up(
        &mut machine,
        json!({ "t": "session.events", "session_id": id, "events": [untagged] }),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert_eq!(state().await, "ready");

    // The agent refusing to open the session, on that account: marked, and a failed session stays.
    let other = start(&app, &mut machine, &token, json!({ "runner_id": runner })).await;
    let opened = json!({ "seq": 1, "at": "2026-12-14T10:00:00Z", "kind": "state", "data": { "state": "failed",
        "error": "The agent refused session/new: Authentication required", "login_id": first } });
    up(
        &mut machine,
        json!({ "t": "session.events", "session_id": other, "events": [opened] }),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));
    for _ in 0..50 {
        if state().await == "expired" {
            return;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    panic!("the account the agent refused wasn't marked expired");
}

#[laravel::test]
async fn a_turn_that_goes_through_clears_the_accounts_mark(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let first = account(&app, &token, "first@example.com").await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({ "runner_id": runner })).await;
    let state = async || app.get("/api/logins").token(&token).await.json()[0]["state"].clone();
    let until = async |want: &str| {
        for _ in 0..50 {
            if state().await == want {
                return;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        panic!("the account never became {want}");
    };

    // Refused (its login folder was gone after a machine restart, 2026-12-26): marked expired.
    refused(&mut machine, &id, 1, "Authentication required", &first).await;
    until("expired").await;
    // The next turn on the same account works: the mark goes.
    let good = json!({ "seq": 2, "at": "2026-12-14T10:01:00Z", "kind": "turn_end", "data": { "stop_reason": "end_turn" } });
    up(
        &mut machine,
        json!({ "t": "session.events", "session_id": id, "events": [good] }),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));
    until("ready").await;

    // One batch, a good turn then a refused one: the last row wins, so the account is marked.
    let good = json!({ "seq": 3, "at": "2026-12-14T10:02:00Z", "kind": "turn_end", "data": { "stop_reason": "end_turn" } });
    let bad = json!({ "seq": 4, "at": "2026-12-14T10:03:00Z", "kind": "turn_end", "data": { "stop_reason": "error", "error": "Authentication required", "login_id": first } });
    up(
        &mut machine,
        json!({ "t": "session.events", "session_id": id, "events": [good, bad] }),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));
    // Core tells the machine why the session stays on the account.
    assert!(matches!(
        next(&mut machine).await,
        Down::SessionLogin { .. }
    ));
    until("expired").await;

    // A cancelled turn proves nothing: the mark stays.
    let cancelled = json!({ "seq": 5, "at": "2026-12-14T10:04:00Z", "kind": "turn_end", "data": { "stop_reason": "cancelled" } });
    up(
        &mut machine,
        json!({ "t": "session.events", "session_id": id, "events": [cancelled] }),
    )
    .await;
    assert!(matches!(next(&mut machine).await, Down::Ack(_)));
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert_eq!(state().await, "expired");
}
