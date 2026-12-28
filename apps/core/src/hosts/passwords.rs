//! A host's stored password (`auth: password`): encrypted with APP_KEY in its own table, loaded
//! only to connect, and never in an answer, an event, an error or a log. Choosing another way to
//! log in clears it.

use std::collections::HashSet;

use laravel::db;
use laravel::model::create;

use crate::http::errors::problem;
use crate::models::{AuthKind, Host, HostPassword};

/// Which of `hosts` have a stored password, without decrypting any.
pub async fn stored(hosts: &[String]) -> laravel::Result<HashSet<String>> {
    let ids: Vec<String> = HostPassword::query()
        .filter(HostPassword::host_id.is_in(hosts))
        .pluck(HostPassword::host_id)
        .await?;
    Ok(ids.into_iter().collect())
}

/// Saves what a request asked for: `None` keeps the stored password, `Some(None)` clears it,
/// `Some(Some(p))` stores `p`. A host that logs in another way keeps none.
pub async fn save(
    host: &str,
    auth: AuthKind,
    change: Option<Option<String>>,
) -> laravel::Result<()> {
    let set = match change {
        None if auth == AuthKind::Password => return Ok(()),
        Some(Some(password)) if auth == AuthKind::Password => Some(password),
        _ => None,
    };
    HostPassword::query()
        .filter(HostPassword::host_id.eq(host))
        .delete()
        .await?;
    if let Some(password) = set {
        create!(HostPassword {
            host_id: host.to_owned(),
            password
        })
        .await?;
    }
    Ok(())
}

/// The password to answer ssh with, for a host that logs in with a stored one. Read raw and
/// decrypted here, so only a value that no longer decrypts (APP_KEY changed) asks the person
/// to enter it again; a database failure stays Core's error.
pub async fn for_connect(host: &Host) -> laravel::Result<Option<String>> {
    if host.auth != AuthKind::Password {
        return Ok(None);
    }
    let stored: Option<String> = db::table("host_passwords")
        .filter(db::col("host_id").eq(&host.id))
        .value("password")
        .await?;
    let Some(stored) = stored else {
        return Ok(None);
    };
    match laravel::crypt::decrypt_string(&stored) {
        Ok(password) => Ok(Some(password)),
        Err(error) => {
            tracing::warn!(host = %host.id, %error, "couldn't read a password; was APP_KEY changed?");
            Err(problem(
                409,
                "Core can't read this host's password: enter it again.",
            ))
        }
    }
}
