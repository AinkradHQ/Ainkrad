//! GitHub connections on Core (E2-10, M2 E3-7 C7): the device login, their order and state, and
//! which one each owner's repos use, against faked GitHub responses.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use laravel::http::client;
use laravel::testing::prelude::*;

const TOKEN: &str = "gho_a_very_secret_github_token_0123";

async fn owner(app: &Application) -> String {
    let code = app::pairing::issue_code(app::models::Kind::App, None)
        .await
        .unwrap()
        .0;
    let json = app
        .post("/api/pair/claim")
        .json(json!({ "code": code, "name": "Mac", "kind": "app", "platform": "macos-arm64" }))
        .await
        .json();
    json["token"].as_str().unwrap().to_owned()
}

fn device_code() -> serde_json::Value {
    json!({ "device_code": "dc-1", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 0 })
}

/// Waits for the background poll to log an event of `kind`.
async fn event(app: &Application, token: &str, kind: &str) -> serde_json::Value {
    for _ in 0..100 {
        let events = app.get("/api/events").token(token).await.json();
        let found = events["events"]
            .as_array()
            .or(events.as_array())
            .and_then(|all| all.iter().find(|e| e["kind"] == kind).cloned());
        if let Some(found) = found {
            return found;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("no {kind} event");
}

/// Two GitHub accounts: `octo-tester` (in the `example` org) and `acme-bot` (in `acme`), told
/// apart by their tokens.
fn two_accounts() -> client::HttpFake {
    let by_token = |first: serde_json::Value, second: serde_json::Value| {
        move |r: &client::Request| {
            if r.has_header("authorization", &format!("Bearer {TOKEN}")) {
                first.clone()
            } else {
                second.clone()
            }
        }
    };
    let repo = |name: &str, pushed: &str| json!({ "full_name": name, "clone_url": format!("https://github.com/{name}.git"), "default_branch": "main", "private": true, "pushed_at": pushed });
    client::fake()
        .with("github.com/login/device/code", device_code())
        .with(
            "github.com/login/oauth/access_token",
            client::sequence()
                .push(json!({ "error": "authorization_pending" }))
                .push(json!({ "access_token": TOKEN, "scope": "repo,read:org,workflow", "token_type": "bearer" }))
                .push(json!({ "access_token": SECOND, "scope": "repo", "token_type": "bearer" })),
        )
        .with(
            "api.github.com/user",
            by_token(
                json!({ "login": "octo-tester", "public_repos": 3, "total_private_repos": 2 }),
                json!({ "login": "acme-bot", "public_repos": 1 }),
            ),
        )
        .with(
            "api.github.com/user/orgs",
            by_token(json!([{ "login": "example" }]), json!([{ "login": "acme" }])),
        )
        .with(
            "api.github.com/user/repos*",
            by_token(
                json!([repo("example/demo", "2026-12-12T09:30:00Z"), repo("shared/tools", "2026-12-01T00:00:00Z")]),
                json!([repo("acme/api", "2026-12-13T00:00:00Z"), repo("Shared/Tools", "2026-12-01T00:00:00Z")]),
            ),
        )
        .prevent_stray_requests()
}

const SECOND: &str = "gho_the_second_account_token_456789";

/// Starts a device login and waits for its `github.logged_in` number `nth` (from 1).
async fn connect(app: &Application, token: &str, nth: usize) -> serde_json::Value {
    app.post("/api/github/login")
        .token(token)
        .await
        .assert_ok()
        .assert_json(json!({ "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900 }));
    for _ in 0..100 {
        let events = app.get("/api/events").token(token).await.json();
        let logged_in: Vec<_> = (events.as_array().unwrap().iter())
            .filter(|e| e["kind"] == "github.logged_in")
            .collect();
        if logged_in.len() >= nth {
            return logged_in[nth - 1]["data"].clone();
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("never logged in to GitHub");
}

#[laravel::test]
async fn connections_are_added_ordered_and_each_repo_uses_the_one_that_reaches_it(
    app: Application,
) {
    let token = owner(&app).await;
    let http = two_accounts();
    app.get("/api/github/repos")
        .token(&token)
        .await
        .assert_status(409);

    let first = connect(&app, &token, 1).await;
    assert_eq!(
        first,
        json!({ "id": first["id"], "login": "octo-tester", "kind": "user", "priority": 1, "state": "ready", "repos": 5,
            "owners": ["octo-tester", "example"], "scopes": ["repo", "read:org", "workflow"] })
    );
    http.assert_sent(|r| {
        r.url().contains("device/code") && r.data()["scope"] == "repo read:org workflow"
    });
    let second = connect(&app, &token, 2).await;
    assert_eq!(
        (second["login"].as_str(), second["priority"].as_u64()),
        (Some("acme-bot"), Some(2))
    );
    let (first_id, second_id) = (
        first["id"].as_str().unwrap(),
        second["id"].as_str().unwrap(),
    );

    // Each repo's owner picks the connection; an owner none reaches gets the first.
    let token_for = async |owner: &str| {
        app::github::for_start(Some(owner))
            .await
            .unwrap()
            .unwrap()
            .token
    };
    assert_eq!(token_for("acme").await, SECOND);
    assert_eq!(token_for("EXAMPLE").await, TOKEN);
    assert_eq!(token_for("stranger").await, TOKEN);

    // Repo search merges every connection, each repo once, most recently pushed first.
    app.get("/api/github/repos")
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!([{ "full_name": "acme/api" }, { "full_name": "example/demo" }, { "full_name": "shared/tools" }]))
        .assert_json_count(3);
    app.get("/api/github/repos?q=TOOLS")
        .token(&token)
        .await
        .assert_json(json!([{ "full_name": "shared/tools" }]))
        .assert_json_count(1);
    http.assert_not_sent(|r| r.url().contains("search/repositories"));

    // Moving the second first makes it the default; tokens never show.
    app.patch(format!("/api/github/{second_id}"))
        .token(&token)
        .json(json!({ "priority": 1 }))
        .await
        .assert_ok()
        .assert_json(json!({ "login": "acme-bot", "priority": 1 }));
    app.get("/api/github").token(&token).await.assert_json(
        json!([{ "id": second_id, "priority": 1 }, { "id": first_id, "priority": 2 }]),
    );
    assert_eq!(token_for("stranger").await, SECOND);
    // On demand, each asks GitHub again for its account, organizations and repos.
    let asked = |http: &client::HttpFake| {
        http.sent()
            .iter()
            .filter(|r| r.url().ends_with("/user/orgs"))
            .count()
    };
    let before = asked(&http);
    app.get("/api/github?refresh=true")
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!([{ "repos": 1 }, { "repos": 5 }]));
    assert_eq!(asked(&http), before + 2);
    for path in ["/api/github", "/api/logins", "/api/events", "/api/me"] {
        let body = app.get(path).token(&token).await.text().to_string();
        assert!(
            !body.contains(TOKEN) && !body.contains(SECOND),
            "{path} leaked a token"
        );
    }
    // Not agent accounts: not listed with them, and their endpoints can't touch them.
    app.get("/api/logins")
        .token(&token)
        .await
        .assert_json(json!([]));
    app.delete(format!("/api/logins/{first_id}"))
        .token(&token)
        .await
        .assert_status(404);

    // Removing one leaves the other, numbered from 1.
    app.delete(format!("/api/github/{second_id}"))
        .token(&token)
        .await
        .assert_status(204);
    app.delete(format!("/api/github/{second_id}"))
        .token(&token)
        .await
        .assert_status(404);
    app.get("/api/github")
        .token(&token)
        .await
        .assert_json(json!([{ "id": first_id, "priority": 1 }]))
        .assert_json_count(1);
    assert_eq!(token_for("acme").await, TOKEN);
}

#[laravel::test]
async fn a_refused_token_expires_its_connection(app: Application) {
    let token = owner(&app).await;
    let _http = client::fake()
        .with("github.com/login/device/code", device_code())
        .with(
            "github.com/login/oauth/access_token",
            json!({ "access_token": TOKEN, "scope": "repo" }),
        )
        .with("api.github.com/user", json!({ "login": "octo-tester" }))
        .with("api.github.com/user/repos*", client::response().status(401))
        .prevent_stray_requests();
    let connected = connect(&app, &token, 1).await;
    // Without read:org the account alone is its owner.
    assert_eq!(connected["owners"], json!(["octo-tester"]));
    app.get("/api/github/repos")
        .token(&token)
        .await
        .assert_status(409);
    let failed = event(&app, &token, "github.login_failed").await;
    assert_eq!(failed["data"]["id"], connected["id"]);
    app.get("/api/github")
        .token(&token)
        .await
        .assert_json(json!([{ "state": "expired" }]));
    assert!(app::github::for_start(None).await.unwrap().is_none());
    // Connecting it again makes it ready, in its place.
    let again = connect(&app, &token, 2).await;
    assert_eq!(
        (again["id"].clone(), again["state"].clone()),
        (connected["id"].clone(), json!("ready"))
    );
}

#[laravel::test]
async fn a_refresh_expires_a_connection_github_refuses(app: Application) {
    let token = owner(&app).await;
    let _http = client::fake()
        .with("github.com/login/device/code", device_code())
        .with(
            "github.com/login/oauth/access_token",
            json!({ "access_token": TOKEN, "scope": "repo" }),
        )
        .with(
            "api.github.com/user",
            client::sequence()
                .push(json!({ "login": "octo-tester" }))
                .push(client::response().status(401)),
        )
        .with("api.github.com/user/orgs", 404)
        .prevent_stray_requests();
    connect(&app, &token, 1).await;
    app.get("/api/github?refresh=true")
        .token(&token)
        .await
        .assert_ok()
        .assert_json(json!([{ "state": "expired" }]));
    event(&app, &token, "github.updated").await;
}

#[laravel::test]
async fn a_cancelled_login_stops_polling_github(app: Application) {
    let token = owner(&app).await;
    let http = client::fake()
        .with("github.com/login/device/code", device_code())
        .with(
            "github.com/login/oauth/access_token",
            json!({ "error": "authorization_pending" }),
        )
        .prevent_stray_requests();
    let polls = |http: &client::HttpFake| {
        http.sent()
            .iter()
            .filter(|r| r.url().contains("access_token"))
            .count()
    };
    // Waits up to two seconds for `done` to hold.
    let until = async |done: &dyn Fn() -> bool| {
        for _ in 0..200 {
            if done() {
                return true;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        false
    };
    app.post("/api/github/login")
        .token(&token)
        .await
        .assert_ok();
    assert!(
        until(&|| polls(&http) > 0).await,
        "Core never polled GitHub"
    );
    app.delete("/api/github/login")
        .token(&token)
        .await
        .assert_status(204);
    // The poll ends at its next turn: the count soon holds still across several polls' time.
    let mut still = 0;
    let mut last = polls(&http);
    for _ in 0..200 {
        tokio::time::sleep(Duration::from_millis(10)).await;
        let now = polls(&http);
        still = if now == last { still + 1 } else { 0 };
        last = now;
        if still == 10 {
            break;
        }
    }
    assert_eq!(still, 10, "Core still polls GitHub");
}

#[laravel::test]
async fn a_denied_login_stores_nothing(app: Application) {
    let token = owner(&app).await;
    let _http = client::fake()
        .with("github.com/login/device/code", device_code())
        .with(
            "github.com/login/oauth/access_token",
            json!({ "error": "access_denied" }),
        )
        .prevent_stray_requests();

    app.post("/api/github/login")
        .token(&token)
        .await
        .assert_ok();
    let failed = event(&app, &token, "github.login_failed").await;
    assert_eq!(failed["data"]["reason"], "The login was denied on GitHub.");
    app.get("/api/github")
        .token(&token)
        .await
        .assert_json(json!([]));
    // App endpoints only.
    app.get("/api/github").await.assert_status(401);
}
