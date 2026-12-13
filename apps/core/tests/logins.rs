//! Agent logins (E2-9): stored encrypted, listed without values, refreshed by machines.
#![allow(clippy::unwrap_used)]

use laravel::db;
use laravel::testing::prelude::*;

const TOKEN: &str = "sk-ant-oat01-a-very-secret-subscription-token";
const FILE: &str = "eyJ0b2tlbiI6InNlY3JldC1maWxlLWJvZHkifQ=="; // {"token":"secret-file-body"}

async fn paired(app: &Application, kind: &str) -> (String, String) {
    let model_kind = if kind == "app" {
        app::models::Kind::App
    } else {
        app::models::Kind::Runner
    };
    let code = app::pairing::issue_code(model_kind, None).await.unwrap().0;
    let json = app
        .post("/api/pair/claim")
        .json(json!({ "code": code, "name": "Box", "kind": kind, "platform": "linux-x64" }))
        .await
        .json();
    (
        json["token"].as_str().unwrap().to_owned(),
        json["device"]["id"].as_str().unwrap().to_owned(),
    )
}

#[laravel::test]
async fn a_login_is_stored_listed_without_values_and_refreshed_by_machines(app: Application) {
    let (owner, owner_id) = paired(&app, "app").await;
    let (machine, machine_id) = paired(&app, "runner").await;
    let login = json!({ "kind": "subscription", "env": { "CLAUDE_CODE_OAUTH_TOKEN": TOKEN }, "files": { "auth.json": FILE } });

    let put = app
        .put("/api/logins/claude")
        .token(&owner)
        .json(login.clone())
        .await;
    put.assert_ok().assert_json(json!({ "version": 1 }));
    app.put("/api/logins/claude")
        .token(&owner)
        .json(login.clone())
        .await
        .assert_json(json!({ "version": 2 }));
    app.get("/api/logins")
        .token(&owner)
        .await
        .assert_ok()
        .assert_json(json!([{ "agent": "claude", "kind": "subscription", "version": 2, "updated_by": owner_id }]));

    // A machine's refreshed copy: refused when it started from an older version.
    let mut copy = login.clone();
    copy["base_version"] = json!(1);
    app.put("/api/runner/logins/claude")
        .token(&machine)
        .json(copy.clone())
        .await
        .assert_status(409);
    copy["base_version"] = json!(2);
    app.put("/api/runner/logins/claude")
        .token(&machine)
        .json(copy)
        .await
        .assert_json(json!({ "version": 3 }));
    app.get("/api/logins")
        .token(&owner)
        .await
        .assert_json(json!([{ "version": 3, "updated_by": machine_id }]));
    // Apps hear of every change, as the listed login: never its secret.
    let updated = last_event(&app, &owner, "login.updated", "claude").await;
    assert_eq!(
        updated["data"],
        json!({ "agent": "claude", "kind": "subscription", "version": 3, "updated_by": machine_id, "updated_at": updated["data"]["updated_at"] })
    );

    // An API key goes in as the agent's key variable.
    app.put("/api/logins/codex")
        .token(&owner)
        .json(json!({ "kind": "api_key", "value": "sk-proj-another-secret-key" }))
        .await
        .assert_json(json!({ "version": 1 }));

    // No value appears in any response, event, or in the database's own copy.
    let mut seen = Vec::new();
    for path in [
        "/api/logins",
        "/api/devices",
        "/api/events",
        "/api/me",
        "/api/runners",
    ] {
        seen.push(app.get(path).token(&owner).await.text());
    }
    seen.extend(
        db::table("events")
            .pluck::<serde_json::Value>("data")
            .await
            .unwrap()
            .iter()
            .map(ToString::to_string),
    );
    let stored = db::table("logins").pluck::<String>("value").await.unwrap();
    assert_eq!(stored.len(), 2, "both logins are in the table");
    seen.extend(stored);
    for text in &seen {
        for secret in [
            TOKEN,
            FILE,
            "secret-file-body",
            "sk-proj-another-secret-key",
            "CLAUDE_CODE_OAUTH_TOKEN",
        ] {
            assert!(!text.contains(secret), "{secret} leaked into {text}");
        }
    }

    app.delete("/api/logins/claude")
        .token(&owner)
        .await
        .assert_status(204);
    let deleted = last_event(&app, &owner, "login.deleted", "claude").await;
    assert_eq!(deleted["data"], json!({ "agent": "claude" }));
    app.delete("/api/logins/claude")
        .token(&owner)
        .await
        .assert_status(404);
    app.get("/api/logins")
        .token(&owner)
        .await
        .assert_json_count(1);
}

#[laravel::test]
async fn bad_logins_are_refused_and_each_token_reaches_only_its_side(app: Application) {
    let (owner, _) = paired(&app, "app").await;
    let (machine, _) = paired(&app, "runner").await;
    let refused = [
        ("claude", json!({ "kind": "subscription" })),
        (
            "claude",
            json!({ "kind": "subscription", "files": { "../../.ssh/id_rsa": "e30=" } }),
        ),
        (
            "claude",
            json!({ "kind": "subscription", "files": { "/etc/passwd": "e30=" } }),
        ),
        (
            "claude",
            json!({ "kind": "subscription", "files": { "auth.json": "not base64!" } }),
        ),
        (
            "claude",
            json!({ "kind": "subscription", "env": { "BAD-NAME": "x" } }),
        ),
        ("claude", json!({ "kind": "api_key" })),
        ("opencode", json!({ "kind": "api_key", "value": "k" })),
        (
            "Claude",
            json!({ "kind": "subscription", "env": { "A": "b" } }),
        ),
        ("claude", json!({ "kind": "oauth", "env": { "A": "b" } })),
    ];
    for (agent, body) in refused {
        app.put(format!("/api/logins/{agent}"))
            .token(&owner)
            .json(body.clone())
            .await
            .assert_status(422);
    }
    let fine = json!({ "kind": "subscription", "env": { "A": "b" } });
    app.put("/api/logins/claude")
        .token(&machine)
        .json(fine.clone())
        .await
        .assert_status(401);
    app.put("/api/runner/logins/claude")
        .token(&owner)
        .json(fine)
        .await
        .assert_status(401);
    app.get("/api/logins")
        .token(&machine)
        .await
        .assert_status(401);
}

/// The newest event of `kind` about `subject`.
async fn last_event(
    app: &Application,
    token: &str,
    kind: &str,
    subject: &str,
) -> serde_json::Value {
    let events = app.get("/api/events").token(token).await.json();
    events
        .as_array()
        .unwrap()
        .iter()
        .rev()
        .find(|e| e["kind"] == kind && e["subject"] == subject)
        .cloned()
        .unwrap_or_else(|| panic!("no {kind} event for {subject}"))
}
