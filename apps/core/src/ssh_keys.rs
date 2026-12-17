//! SSH keys for hosts: generated here (ed25519) or imported (OpenSSH format). The private key is
//! stored encrypted with APP_KEY, never shown, never in an event or a log; a passphrase stays
//! the person's: an encrypted key is kept encrypted, and ssh asks for it in the terminal.

use std::collections::HashMap;

use ainkrad_protocol::api;
use ainkrad_protocol::ids::{HostId, SshKeyId};
use laravel::db;
use laravel::model::create;
use laravel::validation::invalid;
use serde_json::json;
use ssh_key::rand_core::OsRng;
use ssh_key::{Algorithm, HashAlg, LineEnding, PrivateKey};

use crate::event_log;
use crate::hosts::ssh::MAX_JUMPS;
use crate::http::errors::problem;
use crate::models::{AuthKind, Host, SshKey};

/// Every key, by name, with the hosts that use it.
pub async fn list() -> laravel::Result<Vec<api::SshKey>> {
    let keys = SshKey::query().order_by(SshKey::name).get().await?;
    let mut used = used_by().await?;
    Ok(keys
        .iter()
        .map(|key| key.to_api(used.remove(&key.id).unwrap_or_default()))
        .collect())
}

/// Hosts by the key they log in with, or jump (at any hop) through a host that does.
async fn used_by() -> laravel::Result<HashMap<String, Vec<HostId>>> {
    let hosts = Host::query().order_by(Host::name).get().await?;
    let key_of = |host: &Host| host.key_id.clone().filter(|_| host.auth == AuthKind::Key);
    let mut used: HashMap<String, Vec<HostId>> = HashMap::new();
    for host in &hosts {
        let mut chain = vec![host];
        while let Some(next) = (chain.last())
            .and_then(|h| h.jump_host_id.as_ref())
            .and_then(|id| hosts.iter().find(|h| &h.id == id))
            .filter(|next| chain.len() <= MAX_JUMPS && !chain.iter().any(|h| h.id == next.id))
        {
            chain.push(next);
        }
        for key in chain.into_iter().filter_map(key_of) {
            let ids = used.entry(key).or_default();
            if !ids.iter().any(|id| id.as_str() == host.id) {
                ids.push(host.id.clone().into());
            }
        }
    }
    Ok(used)
}

/// Generates an ed25519 key, or imports `private_key`, and says `ssh_key.created`.
pub async fn create(name: String, private_key: Option<String>) -> laravel::Result<api::SshKey> {
    let key = match private_key {
        Some(text) => match PrivateKey::from_openssh(text.trim()) {
            Ok(key) => key,
            Err(_) => invalid!(
                "private_key" => "Paste an OpenSSH private key (-----BEGIN OPENSSH PRIVATE KEY-----). Convert an older one with: ssh-keygen -p -f <file>"
            ),
        },
        None => {
            let mut key = PrivateKey::random(&mut OsRng, Algorithm::Ed25519)
                .map_err(|e| problem(500, format!("Couldn't make a key: {e}")))?;
            key.set_comment(&name);
            key
        }
    };
    let public = key.public_key();
    let encoded = |e: ssh_key::Error| problem(422, format!("Core can't store this key: {e}"));
    let private_key = key.to_openssh(LineEnding::LF).map_err(encoded)?.to_string();
    let public_key = public.to_openssh().map_err(encoded)?;
    db::transaction(async |_| {
        let key = create!(SshKey {
            id: String::from(SshKeyId::generate()),
            name: name.clone(),
            kind: public.algorithm().as_str().to_owned(),
            public_key: public_key.clone(),
            fingerprint: public.fingerprint(HashAlg::Sha256).to_string(),
            encrypted: key.is_encrypted(),
            private_key: private_key.clone(),
        })
        .await?;
        let shown = key.to_api(vec![]);
        event_log::append("ssh_key.created", &key.id, &shown).await?;
        Ok(shown)
    })
    .await
}

/// Deletes a key no host uses, and says `ssh_key.deleted`. The rule is checked under the key's
/// row lock, so an edit picking it waits and then fails. Never decrypts the private key, so one
/// that no longer decrypts can still go.
pub async fn delete(id: &str) -> laravel::Result<()> {
    db::transaction(async |_| {
        db::table("ssh_keys")
            .filter(db::col("id").eq(id))
            .lock_for_update()
            .value::<String>("id")
            .await?;
        if used_by().await?.contains_key(id) {
            return Err(problem(
                409,
                "Hosts use this key: pick another key for them first.",
            ));
        }
        let gone = db::table("ssh_keys")
            .filter(db::col("id").eq(id))
            .delete()
            .await?;
        if gone == 0 {
            return Err(problem(404, "Core holds no such key."));
        }
        event_log::append("ssh_key.deleted", id, json!({ "id": id })).await?;
        Ok(())
    })
    .await
}
