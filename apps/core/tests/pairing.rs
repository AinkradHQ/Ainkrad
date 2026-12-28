//! Pairing and device tokens (E2-2): codes work once, for 10 minutes, for one kind; a token
//! opens only its own kind's routes; a revoked token opens nothing.
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;

/// Pairs a device of `kind` through the API and returns its token.
async fn paired(app: &Application, kind: &str) -> String {
    let code = code(kind).await;
    let response = app
        .post("/api/pair/claim")
        .json(json!({ "code": code, "name": "Test", "kind": kind, "platform": "linux-x64" }))
        .await;
    response.assert_ok();
    response.json()["token"].as_str().unwrap().to_owned()
}

/// A code made the way the Core box makes the first one.
async fn code(kind: &str) -> String {
    let kind = if kind == "runner" {
        app::models::Kind::Runner
    } else {
        app::models::Kind::App
    };
    app::pairing::issue_code(kind, None).await.unwrap().0
}

#[laravel::test]
async fn a_code_pairs_once(app: Application) {
    let code = code("app").await;
    let claim = json!({ "code": code.to_lowercase(), "name": "Laptop", "kind": "app", "platform": "macos-arm64" });

    let first = app.post("/api/pair/claim").json(claim.clone()).await;
    first.assert_ok().assert_json(
        json!({ "device": { "name": "Laptop", "kind": "app", "platform": "macos-arm64" } }),
    );
    assert!(
        first.json()["token"]
            .as_str()
            .unwrap()
            .starts_with("ak_app_")
    );
    first.assert_json_missing_path("device.token_hash");

    app.post("/api/pair/claim")
        .json(claim)
        .await
        .assert_status(422)
        .assert_json(json!({ "error": { "code": "invalid", "fields": { "code": [] } } }));
}

#[laravel::test]
async fn an_expired_code_fails(app: Application) {
    let code = code("app").await;
    app.travel(11.minutes());
    app.post("/api/pair/claim")
        .json(json!({ "code": code, "name": "Laptop", "kind": "app", "platform": "macos-arm64" }))
        .await
        .assert_status(422);
}

#[laravel::test]
async fn a_code_pairs_only_its_kind_and_stays_unspent(app: Application) {
    let code = code("runner").await;
    let claim =
        |kind: &str| json!({ "code": code, "name": "Box", "kind": kind, "platform": "linux-x64" });
    app.post("/api/pair/claim")
        .json(claim("app"))
        .await
        .assert_status(422);
    let response = app.post("/api/pair/claim").json(claim("runner")).await;
    response.assert_ok();
    assert!(
        response.json()["token"]
            .as_str()
            .unwrap()
            .starts_with("ak_run_")
    );
}

#[laravel::test]
async fn claims_are_throttled(app: Application) {
    let claim = json!({ "code": "AAAA-AAAA", "name": "x", "kind": "app", "platform": "x" });
    for _ in 0..5 {
        app.post("/api/pair/claim")
            .json(claim.clone())
            .await
            .assert_status(422);
    }
    let limited = app.post("/api/pair/claim").json(claim).await;
    limited
        .assert_status(429)
        .assert_json(json!({ "error": { "code": "rate_limited" } }));
    assert!(limited.header("retry-after").is_some());
}

#[laravel::test]
async fn tokens_open_only_their_kind(app: Application) {
    let app_token = paired(&app, "app").await;
    let runner_token = paired(&app, "runner").await;

    app.get("/api/devices")
        .token(&app_token)
        .await
        .assert_ok()
        .assert_json_count(2);
    app.get("/api/devices")
        .token(&runner_token)
        .await
        .assert_status(401)
        .assert_json(json!({ "error": { "code": "unauthenticated" } }));
    app.get("/api/devices").await.assert_status(401);
    app.get("/api/devices")
        .token("ak_app_nope")
        .await
        .assert_status(401);

    // `/me` is for both.
    app.get("/api/me")
        .token(&runner_token)
        .await
        .assert_ok()
        .assert_json(
            json!({ "device": { "kind": "runner" }, "core": { "name": "Test Core", "api": 1 } }),
        )
        // Using a token marks the device as seen.
        .assert_json_path_where("device.last_seen_at", |at: String| !at.is_empty());
}

#[laravel::test]
async fn an_app_makes_codes_and_a_runner_code_comes_with_its_install_line(app: Application) {
    let token = paired(&app, "app").await;
    let response = app
        .post("/api/pair/codes")
        .token(&token)
        .json(json!({ "kind": "runner" }))
        .await;
    response.assert_ok();
    let code = response.json()["code"].as_str().unwrap().to_owned();
    assert_eq!(code.len(), 9);
    let install = response.json()["install"].as_str().unwrap().to_owned();
    assert!(install.starts_with("curl -fsSL http"), "{install}");
    assert!(install.ends_with(&format!("/j/{code} | sh")), "{install}");

    app.post("/api/pair/codes")
        .token(&token)
        .json(json!({ "kind": "app" }))
        .await
        .assert_ok()
        .assert_json_missing_path("install");
}

#[laravel::test]
async fn a_revoked_token_stops_working(app: Application) {
    let token = paired(&app, "app").await;
    let other = paired(&app, "app").await;
    let id = app.get("/api/me").token(&other).await.json()["device"]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let url = format!("/api/devices/{id}");

    app.patch(&url)
        .token(&token)
        .json(json!({ "name": "Old laptop" }))
        .await
        .assert_ok()
        .assert_json(json!({ "name": "Old laptop" }));
    app.delete(&url).token(&token).await.assert_status(204);

    app.get("/api/me").token(&other).await.assert_status(401);
    app.get("/api/devices")
        .token(&token)
        .await
        .assert_json_count(1);
    app.delete(&url)
        .token(&token)
        .await
        .assert_status(404)
        .assert_json(json!({ "error": { "code": "not_found", "message": "Device not found." } }));
}

#[laravel::test]
async fn a_device_can_leave_on_its_own(app: Application) {
    let token = paired(&app, "app").await;
    let runner = paired(&app, "runner").await;
    app.delete("/api/me")
        .token(&runner)
        .await
        .assert_status(204);
    app.get("/api/me").token(&runner).await.assert_status(401);
    app.get("/api/devices")
        .token(&token)
        .await
        .assert_json_count(1);
}

#[laravel::test]
async fn the_core_box_makes_the_first_code(app: Application) {
    app.command("pair --runner")
        .await
        .assert_successful()
        .assert_output_contains("-");
    app.command("devices").await.assert_successful();
    app.command("revoke dev_nope").await.assert_failed();
}

#[laravel::test]
async fn the_join_line_serves_a_script_with_the_core_and_code_filled_in(app: Application) {
    let response = app.get("/j/hjgc-7bfg").await;
    response
        .assert_ok()
        .assert_header("content-type", "text/x-shellscript; charset=utf-8");
    let script = response.text();
    assert!(script.starts_with("#!/bin/sh"));
    assert!(script.contains("CODE='HJGC-7BFG'"), "{script}");
    assert!(script.contains(&format!("CORE='{}'", app::pairing::core_url())));
    assert!(!script.contains("{{"));
}

#[laravel::test]
async fn the_join_line_refuses_anything_but_a_code(app: Application) {
    for path in [
        "/j/short",
        "/j/ABCD-12345",
        "/j/AB'D-1234",
        "/j/AB%20D-1234",
    ] {
        app.get(path).await.assert_status(404);
    }
}

#[laravel::test]
async fn core_s_own_server_joins_only_when_installed_for_it(app: Application) {
    let token = paired(&app, "app").await;
    // No MACHINE_HERE_FILE, as outside `ainkrad core install`: the button is off, a request refused.
    let here = app.get("/api/runners/here").token(&token).await;
    here.assert_ok();
    assert_eq!(here.json(), json!({ "available": false }));
    let join = app
        .post("/api/runners/here")
        .token(&token)
        .json(json!({}))
        .await;
    join.assert_status(409);
    assert!(
        join.json()["error"]["message"]
            .as_str()
            .unwrap()
            .contains("ainkrad core install")
    );
    // Machines don't ask for this; apps do.
    let runner = paired(&app, "runner").await;
    app.get("/api/runners/here")
        .token(&runner)
        .await
        .assert_status(401);
}
