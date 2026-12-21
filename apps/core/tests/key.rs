//! `key:check`: a database from a Core with another APP_KEY is told apart from a readable one.
#![allow(clippy::unwrap_used)]

use app::secrets::{Opened, check};
use laravel::testing::prelude::*;

const KEY: &str = "base64:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=";

fn with_a_key() -> Application {
    app::testing::configure().with_env("APP_KEY", KEY).create()
}

async fn password(host: &str, value: &str) {
    laravel::db::query!(
        "INSERT INTO hosts (id, name, hostname, port, auth, forwards, options, created_at, updated_at)
         VALUES ({host}, {host}, {host}, 22, 'password', '[]', '{{}}', now(), now())"
    )
    .insert()
    .await
    .unwrap();
    laravel::db::query!(
        "INSERT INTO host_passwords (host_id, password, created_at, updated_at) VALUES ({host}, {value}, now(), now())"
    )
    .insert()
    .await
    .unwrap();
}

#[laravel::test(app = with_a_key)]
async fn secrets_of_another_key_are_counted_as_unreadable(app: Application) {
    password("hst_1", &laravel::crypt::encrypt_string("mine").unwrap()).await;
    app.command("key:check").await.assert_successful();

    // Encrypted by a Core with another key.
    let theirs = laravel::crypt::encrypt_string("theirs").unwrap();
    let theirs = theirs.replace(&theirs[20..40], &theirs[21..41]);
    password("hst_2", &theirs).await;
    let kinds = check().await.unwrap();
    assert_eq!(
        kinds[2],
        Opened {
            what: "Host passwords",
            stored: 2,
            opened: 1
        }
    );
    app.command("key:check")
        .await
        .assert_failed()
        .assert_error_output_contains("1 can't be read with this Core's key");
}
