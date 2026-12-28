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

/// Adds an account for `agent` and returns it.
async fn add(
    app: &Application,
    token: &str,
    agent: &str,
    label: Option<&str>,
) -> serde_json::Value {
    let mut body = json!({ "agent": agent, "kind": "subscription", "env": { "CLAUDE_CODE_OAUTH_TOKEN": TOKEN }, "files": { "auth.json": FILE } });
    if let Some(label) = label {
        body["label"] = json!(label);
    }
    let added = app.post("/api/logins").token(token).json(body).await;
    added.assert_created();
    added.json()
}

#[laravel::test]
async fn accounts_are_added_listed_without_values_and_refreshed_by_machines(app: Application) {
    let (owner, owner_id) = paired(&app, "app").await;
    let (machine, machine_id) = paired(&app, "runner").await;

    let first = add(&app, &owner, "claude", None).await;
    let id = first["id"].as_str().unwrap().to_owned();
    assert!(id.starts_with("lgn_"), "{id}");
    assert_eq!(
        first,
        json!({ "id": id, "agent": "claude", "label": "Account 1", "priority": 1, "state": "ready", "limited_until": null,
            "kind": "subscription", "version": 1, "updated_by": owner_id, "updated_at": first["updated_at"] })
    );

    // A machine's refreshed copy goes to its account: refused when it started from an older version.
    let copy = |base: u64| json!({ "kind": "subscription", "env": { "CLAUDE_CODE_OAUTH_TOKEN": TOKEN }, "base_version": base });
    app.put(format!("/api/runner/logins/{id}"))
        .token(&machine)
        .json(copy(1))
        .await
        .assert_json(json!({ "version": 2 }));
    app.put(format!("/api/runner/logins/{id}"))
        .token(&machine)
        .json(copy(1))
        .await
        .assert_status(409);
    app.put("/api/runner/logins/lgn_none")
        .token(&machine)
        .json(copy(1))
        .await
        .assert_status(404);
    // A machine adds one it logged in itself.
    let made = app
        .post("/api/runner/logins")
        .token(&machine)
        .json(json!({ "agent": "claude", "label": "me@example.com", "kind": "subscription", "env": { "A": "b" } }))
        .await;
    made.assert_created()
        .assert_json(json!({ "label": "me@example.com", "priority": 2, "updated_by": machine_id }));
    app.get("/api/logins")
        .token(&owner)
        .await
        .assert_ok()
        .assert_json(
            json!([{ "id": id, "version": 2, "updated_by": machine_id }, { "priority": 2 }]),
        );
    // Apps hear of every change, as the listed account: never its secret.
    let updated = last_event(&app, &owner, "login.updated", &id).await;
    assert_eq!(updated["data"]["version"], 2);

    // An API key goes in as the agent's key variable.
    app.post("/api/logins")
        .token(&owner)
        .json(json!({ "agent": "codex", "kind": "api_key", "value": "sk-proj-another-secret-key" }))
        .await
        .assert_created();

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
    assert_eq!(stored.len(), 3, "every account is in the table");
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

    // Deleting the first moves the second up.
    app.delete(format!("/api/logins/{id}"))
        .token(&owner)
        .await
        .assert_status(204);
    let deleted = last_event(&app, &owner, "login.deleted", &id).await;
    assert_eq!(deleted["data"], json!({ "id": id, "agent": "claude" }));
    app.delete(format!("/api/logins/{id}"))
        .token(&owner)
        .await
        .assert_status(404);
    app.get("/api/logins")
        .token(&owner)
        .await
        .assert_json(json!([{ "agent": "claude", "label": "me@example.com", "priority": 1 }, { "agent": "codex" }]));
}

#[laravel::test]
async fn moving_an_account_numbers_the_others_again(app: Application) {
    let (owner, _) = paired(&app, "app").await;
    let a = add(&app, &owner, "claude", Some("a")).await["id"].clone();
    add(&app, &owner, "claude", Some("b")).await;
    let c = add(&app, &owner, "claude", Some("c")).await["id"].clone();
    add(&app, &owner, "codex", Some("x")).await;
    let order = |list: serde_json::Value| -> Vec<(String, u64)> {
        (list.as_array().unwrap().iter())
            .map(|l| {
                (
                    l["label"].as_str().unwrap().to_owned(),
                    l["priority"].as_u64().unwrap(),
                )
            })
            .collect()
    };
    let moved = app
        .patch(format!("/api/logins/{}", c.as_str().unwrap()))
        .token(&owner)
        .json(json!({ "priority": 1, "label": "  c2 " }))
        .await;
    moved
        .assert_ok()
        .assert_json(json!({ "label": "c2", "priority": 1 }));
    let list = app.get("/api/logins").token(&owner).await.json();
    assert_eq!(
        order(list),
        [
            ("c2".into(), 1),
            ("a".into(), 2),
            ("b".into(), 3),
            ("x".into(), 1)
        ]
    );
    // Past the end is last.
    app.patch(format!("/api/logins/{}", a.as_str().unwrap()))
        .token(&owner)
        .json(json!({ "priority": 9 }))
        .await
        .assert_ok();
    let list = app.get("/api/logins").token(&owner).await.json();
    assert_eq!(
        order(list),
        [
            ("c2".into(), 1),
            ("b".into(), 2),
            ("a".into(), 3),
            ("x".into(), 1)
        ]
    );
    // Logging in again replaces the value, keeps the label and place, and makes it ready.
    let c = c.as_str().unwrap();
    laravel::db::query!("UPDATE logins SET state = 'expired' WHERE id = {c}")
        .statement()
        .await
        .unwrap();
    let again = app
        .put(format!("/api/logins/{c}"))
        .token(&owner)
        .json(json!({ "agent": "claude", "kind": "api_key", "value": "sk-ant-api-new-key" }))
        .await;
    again.assert_ok().assert_json(
        json!({ "id": c, "label": "c2", "priority": 1, "state": "ready", "kind": "api_key", "version": 2 }),
    );
    app.put("/api/logins/lgn_none")
        .token(&owner)
        .json(json!({ "agent": "claude", "kind": "api_key", "value": "k" }))
        .await
        .assert_status(404);
    // Another agent's login never lands on it.
    app.put(format!("/api/logins/{c}"))
        .token(&owner)
        .json(json!({ "agent": "codex", "kind": "api_key", "value": "sk-proj-key" }))
        .await
        .assert_unprocessable();
    app.patch("/api/logins/lgn_none")
        .token(&owner)
        .json(json!({ "priority": 1 }))
        .await
        .assert_status(404);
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
        (
            "github",
            json!({ "kind": "subscription", "env": { "A": "b" } }),
        ),
    ];
    for (agent, mut body) in refused {
        body["agent"] = json!(agent);
        app.post("/api/logins")
            .token(&owner)
            .json(body.clone())
            .await
            .assert_status(422);
    }
    let fine = json!({ "agent": "claude", "kind": "subscription", "env": { "A": "b" } });
    app.post("/api/logins")
        .token(&machine)
        .json(fine.clone())
        .await
        .assert_status(401);
    app.post("/api/runner/logins")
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

#[laravel::test]
async fn accounts_added_at_once_each_get_their_own_place(app: Application) {
    let (owner, _) = paired(&app, "app").await;
    let labels: Vec<String> = (0..6).map(|n| format!("a{n}")).collect();
    let adds = labels
        .iter()
        .map(|label| add(&app, &owner, "claude", Some(label)));
    futures_util::future::join_all(adds).await;
    let list = app.get("/api/logins").token(&owner).await.json();
    let mut places: Vec<u64> = (list.as_array().unwrap().iter())
        .map(|l| l["priority"].as_u64().unwrap())
        .collect();
    places.sort_unstable();
    assert_eq!(places, [1, 2, 3, 4, 5, 6]);
}

#[derive(db::FromRow)]
struct Account {
    id: String,
    agent: String,
    label: String,
    priority: i32,
}

#[laravel::test]
async fn logins_held_before_accounts_become_each_agents_first(app: Application) {
    let (_, device) = paired(&app, "app").await;
    // The logins table as it was: one row per agent, keyed by its name.
    db::query!("DROP TABLE logins").statement().await.unwrap();
    db::query!(
        "CREATE TABLE logins (name varchar(255) PRIMARY KEY, kind varchar(255) NOT NULL, \
         value text NOT NULL, version bigint NOT NULL, \
         updated_by varchar(255) NOT NULL REFERENCES devices(id), \
         created_at timestamp(6), updated_at timestamp(6), meta jsonb)"
    )
    .statement()
    .await
    .unwrap();
    let github_meta = r#"{"login": "octo-tester"}"#;
    db::query!(
        "INSERT INTO logins (name, kind, value, version, updated_by, meta) VALUES \
         ('claude', 'subscription', 'cipher', 3, {device}, NULL), \
         ('github', 'oauth', 'cipher', 1, {device}, {github_meta}::jsonb)"
    )
    .statement()
    .await
    .unwrap();

    app::logins::make_accounts().await.unwrap();

    let rows: Vec<Account> =
        db::query!("SELECT id, agent, label, priority FROM logins ORDER BY agent")
            .select_as::<Account>()
            .await
            .unwrap();
    let shown: Vec<_> = (rows.iter())
        .map(|r| (r.agent.as_str(), r.label.as_str(), r.priority))
        .collect();
    assert_eq!(
        shown,
        [("claude", "Account 1", 1), ("github", "octo-tester", 1)]
    );
    assert!(
        rows.iter()
            .all(|r| r.id.starts_with("lgn_") && r.id.len() == 30)
    );
    let key = db::query!(
        "SELECT a.attname::text FROM pg_index i JOIN pg_attribute a \
         ON a.attrelid = i.indrelid AND a.attnum = ANY(i.indkey) \
         WHERE i.indrelid = 'logins'::regclass AND i.indisprimary"
    )
    .scalar::<String>()
    .await
    .unwrap();
    assert_eq!(key.as_deref(), Some("id"));
}
