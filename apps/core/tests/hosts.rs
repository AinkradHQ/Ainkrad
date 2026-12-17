//! Hosts and SSH keys (M3): CRUD per the contract, each write an event in its transaction; the
//! boundary refuses anything that could reach ssh as an option; private keys stay encrypted.
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/terminals.rs"]
mod support;
use support::paired;

/// A throwaway key made for these tests (`ssh-keygen -t ed25519 -C fixture`).
const KEY: &str = "-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACC8Ip1IMqz4q8x7q8IDAlHRMBWJsyEAo5oYgkV/Mkf5fwAAAJCNW4VKjVuF
SgAAAAtzc2gtZWQyNTUxOQAAACC8Ip1IMqz4q8x7q8IDAlHRMBWJsyEAo5oYgkV/Mkf5fw
AAAEALXrtI/2EWAn4M9P/dizrt122/fN3sxETw2X2Xg4UolLwinUgyrPirzHurwgMCUdEw
FYmzIQCjmhiCRX8yR/l/AAAAB2ZpeHR1cmUBAgMEBQY=
-----END OPENSSH PRIVATE KEY-----
";
/// The same with the passphrase `test-passphrase`.
const ENCRYPTED_KEY: &str = "-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0AAAAGAAAABDzfJ5pe2
XnyzldQ2Tv+fdEAAAAGAAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAAIJWYObaUKnrLccLi
EMtGQkF/Xlt2Q3FssV9VRf1kEYwyAAAAkIqsr2DohSWYP9bW6v9o0H8k4ZvPU6vOuZS7Jw
amVWtFUI+vLWyQSqX5BMZo6i5bmLt9N7FO+xQWC/iyGri5EKitUWMVO3Rqm2WulGCqWuF5
mMT2nOEceTMZ40igrrKEW2/BqjwW8eKeKLypHsoYM8Gt0XXEkfAeUBRZIDo6IzaGj+/ev6
m2jmVNliCxdg+WVw==
-----END OPENSSH PRIVATE KEY-----
";
/// A line from inside the private key: it must never be stored or said in the clear.
const KEY_BODY: &str = "AAAEALXrtI/2EWAn4M9P/dizrt122/fN3sxETw2X2Xg4UolLwinUgyrPirzHurwgMCUdEw";

async fn token(app: &Application) -> String {
    paired(app, app::models::Kind::App).await.0
}

async fn events(app: &Application, token: &str) -> Vec<Value> {
    let events = app.get("/api/events").token(token).await.json();
    events.as_array().unwrap().clone()
}

#[laravel::test]
async fn a_host_is_added_changed_cleared_and_deleted_with_events(app: Application) {
    let token = token(&app).await;
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "demo" }))
        .await
        .json()["id"]
        .clone();
    let created = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({
            "user": "deploy", "hostname": "web.example.com", "group": "Production",
            "forwards": [{ "local_port": 5432, "remote_host": "localhost", "remote_port": 5432 }],
            "options": { "ServerAliveInterval": "30" }, "projects": [project], "notes": "the web box"
        }))
        .await;
    created.assert_created().assert_json(json!({
        "name": "web.example.com", "user": "deploy", "port": 22, "auth": { "kind": "agent" },
        "group": "Production", "projects": [project], "status": "unknown",
        "options": { "ServerAliveInterval": "30" },
    }));
    let id = created.json()["id"].as_str().unwrap().to_owned();
    assert!(id.starts_with("hst_"));

    let edited = app
        .patch(format!("/api/hosts/{id}"))
        .token(&token)
        .json(json!({ "name": "web", "port": 2222 }))
        .await;
    edited.assert_ok().assert_json(
        json!({ "name": "web", "port": 2222, "user": "deploy", "group": "Production" }),
    );
    // The Mac's kit never sends null: "" clears an optional field, and so does null.
    let cleared = app
        .patch(format!("/api/hosts/{id}"))
        .token(&token)
        .json(json!({ "group": "", "user": "", "notes": null, "os": "" }))
        .await
        .assert_ok()
        .json();
    for field in ["group", "user", "notes", "os"] {
        assert!(cleared.get(field).is_none(), "{field} cleared: {cleared}");
    }
    assert_eq!(
        app.get("/api/hosts").token(&token).await.json()[0]["name"],
        "web"
    );

    app.delete(format!("/api/hosts/{id}"))
        .token(&token)
        .await
        .assert_no_content();
    app.get(format!("/api/hosts/{id}"))
        .token(&token)
        .await
        .assert_not_found();
    let kinds: Vec<Value> = events(&app, &token)
        .await
        .into_iter()
        .filter(|e| e["kind"].as_str().unwrap().starts_with("host."))
        .map(|e| e["kind"].clone())
        .collect();
    assert_eq!(
        kinds,
        [
            "host.created",
            "host.updated",
            "host.updated",
            "host.deleted"
        ]
    );
}

#[laravel::test]
async fn anything_that_could_reach_ssh_as_an_option_is_refused(app: Application) {
    let token = token(&app).await;
    let refused = async |body: Value, field: &str| {
        let answer = app
            .post("/api/hosts")
            .token(&token)
            .json(body.clone())
            .await;
        answer.assert_unprocessable();
        assert!(
            answer.json()["error"]["fields"].get(field).is_some(),
            "{field} for {body}: {}",
            answer.json()
        );
    };
    refused(json!({ "hostname": "-oProxyCommand=id" }), "hostname").await;
    refused(json!({ "hostname": "web\nProxyCommand id" }), "hostname").await;
    refused(
        json!({ "hostname": "web", "user": "-oProxyCommand=id" }),
        "user",
    )
    .await;
    refused(json!({ "hostname": "web", "user": "root id" }), "user").await;
    refused(json!({ "hostname": "web", "port": 0 }), "port").await;
    refused(json!({ "hostname": "web", "port": 70000 }), "port").await;
    refused(
        json!({ "hostname": "web", "options": { "ProxyCommand": "id" } }),
        "options.ProxyCommand",
    )
    .await;
    refused(
        json!({ "hostname": "web", "options": { "StrictHostKeyChecking": "no" } }),
        "options.StrictHostKeyChecking",
    )
    .await;
    refused(
        json!({ "hostname": "web", "forwards": [{ "local_port": 1, "remote_host": "-R1:x:1", "remote_port": 1 }] }),
        "forwards.0.remote_host",
    )
    .await;
    refused(
        json!({ "hostname": "web", "auth": { "kind": "key" } }),
        "auth.key_id",
    )
    .await;
    refused(
        json!({ "hostname": "web", "auth": { "kind": "key", "key_id": "key_nope" } }),
        "auth.key_id",
    )
    .await;
    refused(
        json!({ "hostname": "web", "jump_host_id": "hst_nope" }),
        "jump_host_id",
    )
    .await;
    refused(
        json!({ "hostname": "web", "projects": ["prj_nope"] }),
        "projects",
    )
    .await;

    app.post("/api/hosts")
        .token(&token)
        .json(json!({ "hostname": "web" }))
        .await
        .assert_created();
    refused(json!({ "hostname": "web" }), "name").await;
    assert!(
        !events(&app, &token)
            .await
            .iter()
            .any(|e| e.to_string().contains("ProxyCommand")),
        "nothing refused was stored"
    );
}

#[laravel::test]
async fn an_import_adds_all_or_none_and_resolves_jump_hosts_by_name(app: Application) {
    let token = token(&app).await;
    let bad = app
        .post("/api/hosts/import")
        .token(&token)
        .json(json!({ "hosts": [{ "hostname": "a.example.com" }, { "hostname": "-x" }] }))
        .await;
    bad.assert_unprocessable();
    assert!(
        bad.json()["error"]["fields"]
            .get("hosts.1.hostname")
            .is_some()
    );
    assert_eq!(app.get("/api/hosts").token(&token).await.json(), json!([]));

    let imported = app
        .post("/api/hosts/import")
        .token(&token)
        .json(json!({ "hosts": [
            { "name": "inner", "hostname": "10.0.0.5", "jump_host": "bastion" },
            { "name": "bastion", "user": "ops", "hostname": "bastion.example.com", "port": 2200 },
        ] }))
        .await;
    imported.assert_created();
    let hosts = imported.json();
    assert_eq!(hosts[0]["jump_host_id"], hosts[1]["id"]);
    // The jump host can't go while a host jumps through it.
    let bastion = hosts[1]["id"].as_str().unwrap();
    let refused = app
        .delete(format!("/api/hosts/{bastion}"))
        .token(&token)
        .await;
    refused.assert_status(409);
    assert!(
        refused.json()["error"]["message"]
            .as_str()
            .unwrap()
            .contains("inner")
    );
    // "" clears the jump host (the Mac's kit never sends null); then it can go.
    let inner = hosts[0]["id"].as_str().unwrap();
    let cleared = app
        .patch(format!("/api/hosts/{inner}"))
        .token(&token)
        .json(json!({ "jump_host_id": "" }))
        .await
        .assert_ok()
        .json();
    assert!(cleared.get("jump_host_id").is_none(), "{cleared}");
    app.delete(format!("/api/hosts/{bastion}"))
        .token(&token)
        .await
        .assert_no_content();
    let created = events(&app, &token)
        .await
        .into_iter()
        .filter(|e| e["kind"] == "host.created")
        .count();
    assert_eq!(created, 2);
}

#[laravel::test]
async fn keys_are_generated_or_imported_and_stay_encrypted_at_rest(app: Application) {
    let token = token(&app).await;
    let made = app
        .post("/api/ssh-keys")
        .token(&token)
        .json(json!({ "name": "laptop" }))
        .await;
    made.assert_created().assert_json(
        json!({ "name": "laptop", "type": "ssh-ed25519", "encrypted": false, "used_by": [] }),
    );
    let made = made.json();
    assert!(
        made["public_key"]
            .as_str()
            .unwrap()
            .starts_with("ssh-ed25519 AAAA")
    );
    assert!(made["fingerprint"].as_str().unwrap().starts_with("SHA256:"));

    let imported = app
        .post("/api/ssh-keys")
        .token(&token)
        .json(json!({ "name": "fixture", "private_key": KEY }))
        .await;
    imported.assert_created().assert_json(json!({
        "type": "ssh-ed25519",
        "fingerprint": "SHA256:hrxn6lgoB1ca8OPZOWJi2siNPsoxxDr2rkFpTUoNfK0",
        "public_key": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILwinUgyrPirzHurwgMCUdEwFYmzIQCjmhiCRX8yR/l/ fixture",
    }));
    let key_id = imported.json()["id"].as_str().unwrap().to_owned();
    // A key with a passphrase stays encrypted: ssh asks for it, Core never sees it.
    app.post("/api/ssh-keys")
        .token(&token)
        .json(json!({ "name": "locked", "private_key": ENCRYPTED_KEY }))
        .await
        .assert_created()
        .assert_json(json!({ "encrypted": true }));
    app.post("/api/ssh-keys")
        .token(&token)
        .json(json!({ "name": "junk", "private_key": "-----BEGIN RSA PRIVATE KEY-----\nxx\n" }))
        .await
        .assert_unprocessable();
    app.post("/api/ssh-keys")
        .token(&token)
        .json(json!({ "name": "fixture" }))
        .await
        .assert_unprocessable();

    // At rest: ciphertext only; the API, the list and every event leave it out.
    let stored: Vec<String> = laravel::db::table("ssh_keys")
        .pluck("private_key")
        .await
        .unwrap();
    assert_eq!(stored.len(), 3);
    assert!(
        stored
            .iter()
            .all(|s| !s.contains("PRIVATE KEY") && !s.contains(KEY_BODY))
    );
    let list = app
        .get("/api/ssh-keys")
        .token(&token)
        .await
        .json()
        .to_string();
    let log = events(&app, &token).await;
    for said in [list, serde_json::to_string(&log).unwrap()] {
        assert!(!said.contains("PRIVATE KEY") && !said.contains(KEY_BODY));
    }
    let key = app::models::SshKey::find(key_id.as_str())
        .await
        .unwrap()
        .unwrap();
    assert!(key.private_key.contains(KEY_BODY), "it decrypts back");

    // In use, a key stays; unused, it goes.
    let host = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "hostname": "web", "auth": { "kind": "key", "key_id": key_id } }))
        .await
        .json();
    let keys = app.get("/api/ssh-keys").token(&token).await.json();
    let fixture = keys
        .as_array()
        .unwrap()
        .iter()
        .find(|k| k["id"] == key_id.as_str())
        .unwrap();
    assert_eq!(fixture["used_by"], json!([host["id"]]));
    app.delete(format!("/api/ssh-keys/{key_id}"))
        .token(&token)
        .await
        .assert_status(409);
    let made_id = made["id"].as_str().unwrap();
    app.delete(format!("/api/ssh-keys/{made_id}"))
        .token(&token)
        .await
        .assert_no_content();
    let kinds: Vec<Value> = events(&app, &token)
        .await
        .into_iter()
        .filter(|e| e["kind"].as_str().unwrap().starts_with("ssh_key."))
        .map(|e| e["kind"].clone())
        .collect();
    assert_eq!(
        kinds,
        [
            "ssh_key.created",
            "ssh_key.created",
            "ssh_key.created",
            "ssh_key.deleted"
        ]
    );
}

#[laravel::test]
async fn a_host_keeps_its_last_50_sessions_and_they_go_with_it(app: Application) {
    use app::models::{HostConnection, TermState, Terminal};
    use laravel::model::create;

    let token = token(&app).await;
    let host = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "hostname": "web" }))
        .await
        .json();
    let host_id = host["id"].as_str().unwrap().to_owned();
    let now = laravel::now().timestamp();
    for minutes in 1..=50 {
        create!(HostConnection {
            id: String::from(ainkrad_protocol::ids::HostConnectionId::generate()),
            host_id: host_id.clone(),
            runner_id: "dev_1".to_owned(),
            terminal_id: format!("trm_old{minutes}"),
            ended_at: Some(now),
            created_at: now - laravel::time::SignedDuration::from_mins(minutes),
        })
        .await
        .unwrap();
    }
    let terminal = create!(Terminal {
        id: "trm_new".to_owned(),
        runner_id: "dev_1".to_owned(),
        folder: laravel::db::Json(ainkrad_protocol::api::TerminalFolder::Home),
        title: "web".to_owned(),
        renamed: false,
        state: TermState::Running,
        host_id: Some(host_id.clone()),
    })
    .await
    .unwrap();
    app::hosts::connections::opened(&host_id, &terminal)
        .await
        .unwrap();

    let all = app
        .get(format!("/api/hosts/{host_id}/connections?limit=50"))
        .token(&token)
        .await
        .json();
    let ids: Vec<&str> = (all.as_array().unwrap().iter())
        .map(|c| c["terminal_id"].as_str().unwrap())
        .collect();
    assert_eq!(ids.len(), 50);
    assert_eq!(
        (ids[0], ids[49]),
        ("trm_new", "trm_old49"),
        "the oldest went"
    );
    assert_eq!(all[0]["state"], "running");
    let page = app
        .get(format!("/api/hosts/{host_id}/connections"))
        .token(&token)
        .await
        .json();
    assert_eq!(page.as_array().unwrap().len(), 20, "20 unless asked");

    app.delete(format!("/api/hosts/{host_id}"))
        .token(&token)
        .await
        .assert_no_content();
    assert_eq!(HostConnection::query().count().await.unwrap(), 0);
}
