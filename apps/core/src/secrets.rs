//! Whether what Core keeps encrypted with `APP_KEY` still opens: agent and GitHub logins, SSH keys
//! and host passwords. A database restored from another Core needs that Core's key, and without
//! it every one of these is unreadable while everything else looks fine.

use laravel::{crypt, db};

/// Every encrypted column: what it holds, its table and its name.
const COLUMNS: [(&str, &str, &str); 3] = [
    ("Logins", "logins", "value"),
    ("SSH keys", "ssh_keys", "private_key"),
    ("Host passwords", "host_passwords", "password"),
];

/// How many of one kind open with the key Core has now (`APP_KEY`, then `APP_PREVIOUS_KEYS`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Opened {
    pub what: &'static str,
    pub stored: usize,
    pub opened: usize,
}

/// Tries every stored secret. A table that isn't there yet holds none.
pub async fn check() -> laravel::Result<Vec<Opened>> {
    let mut kinds = Vec::new();
    for (what, table, column) in COLUMNS {
        let there = db::query!("SELECT to_regclass({table}) IS NOT NULL")
            .scalar::<bool>()
            .await?;
        let values: Vec<String> = if there == Some(true) {
            db::table(table).pluck(column).await?
        } else {
            Vec::new()
        };
        let opened = values
            .iter()
            .filter(|value| crypt::decrypt_string(value).is_ok());
        kinds.push(Opened {
            what,
            stored: values.len(),
            opened: opened.count(),
        });
    }
    Ok(kinds)
}
