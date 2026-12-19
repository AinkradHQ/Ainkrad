//! Stored host passwords: write-only, encrypted at rest, never in an answer or an event, only
//! for a host that signs in with one and reaches it straight.
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/terminals.rs"]
mod support;
use support::paired;

/// What a person typed; spaces around are kept (TrimStrings leaves passwords alone).
const PASSWORD: &str = "  correct horse battery  ";

#[laravel::test]
async fn a_password_is_stored_encrypted_and_never_said_back(app: Application) {
    let token = paired(&app, app::models::Kind::App).await.0;
    let made = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "web", "hostname": "web", "auth": { "kind": "password" }, "password": PASSWORD }))
        .await;
    made.assert_created()
        .assert_json(json!({ "has_password": true }));
    let id = made.json()["id"].as_str().unwrap().to_owned();

    let stored: Vec<String> = laravel::db::table("host_passwords")
        .pluck("password")
        .await
        .unwrap();
    assert_eq!(stored.len(), 1);
    assert!(!stored[0].contains("horse"), "ciphertext only");
    let kept = app::models::HostPassword::find(id.as_str())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(kept.password.as_str(), PASSWORD, "decrypts back, as typed");
    let said = [
        app.get("/api/hosts").token(&token).await.json().to_string(),
        app.get(format!("/api/hosts/{id}"))
            .token(&token)
            .await
            .json()
            .to_string(),
        app.get("/api/events")
            .token(&token)
            .await
            .json()
            .to_string(),
    ];
    assert!(
        said.iter().all(|s| !s.contains("horse")),
        "never in an answer or an event"
    );

    // Absent keeps it; "" clears it.
    let patch = async |body: Value| {
        let answer = app
            .patch(format!("/api/hosts/{id}"))
            .token(&token)
            .json(body)
            .await;
        answer.assert_ok();
        answer.json()
    };
    assert_eq!(patch(json!({ "notes": "x" })).await["has_password"], true);
    assert_eq!(
        patch(json!({ "password": "" })).await["has_password"],
        false
    );
    assert_eq!(
        patch(json!({ "password": "again" })).await["has_password"],
        true
    );
    // Signing in another way clears it.
    assert_eq!(
        patch(json!({ "auth": { "kind": "agent" } })).await["has_password"],
        false
    );
    assert_eq!(app::models::HostPassword::query().count().await.unwrap(), 0);
}

#[laravel::test]
async fn a_password_is_only_for_a_password_host_reached_straight(app: Application) {
    let token = paired(&app, app::models::Kind::App).await.0;
    let refused = async |body: Value| {
        let answer = app.post("/api/hosts").token(&token).json(body).await;
        answer.assert_unprocessable();
        let text = answer.json().to_string();
        assert!(
            !text.contains("s3cret"),
            "the password isn't in the error: {text}"
        );
        answer.json()["error"]["fields"]["password"][0].clone()
    };
    assert_eq!(
        refused(json!({ "hostname": "a", "password": "s3cret" })).await,
        "A password is kept only for a host that signs in with one."
    );
    let jump = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "hostname": "bastion" }))
        .await
        .json();
    let behind = json!({ "hostname": "b", "auth": { "kind": "password" }, "password": "s3cret",
        "jump_host_id": jump["id"] });
    assert!(
        refused(behind)
            .await
            .as_str()
            .unwrap()
            .contains("without a jump host")
    );
    assert!(
        refused(json!({ "hostname": "c", "auth": { "kind": "password" }, "password": "a\nb" }))
            .await
            .as_str()
            .unwrap()
            .contains("control characters")
    );
    // Adding a jump host to a host with a stored password is refused too.
    let web = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "hostname": "web", "auth": { "kind": "password" }, "password": "s3cret" }))
        .await
        .json();
    let web = web["id"].as_str().unwrap();
    app.patch(format!("/api/hosts/{web}"))
        .token(&token)
        .json(json!({ "jump_host_id": jump["id"] }))
        .await
        .assert_unprocessable();
    // Deleting the host deletes its password.
    app.delete(format!("/api/hosts/{web}"))
        .token(&token)
        .await
        .assert_no_content();
    assert_eq!(app::models::HostPassword::query().count().await.unwrap(), 0);
}
