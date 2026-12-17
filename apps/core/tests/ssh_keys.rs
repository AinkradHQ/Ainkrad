//! SSH keys (M3): generated or imported, encrypted at rest, never shown or said in an event,
//! and kept while a host uses them.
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
