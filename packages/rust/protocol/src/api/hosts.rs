//! Hosts (places you SSH into) and the SSH keys Core holds for them, as the REST API and the
//! `host.*` and `ssh_key.*` events show them. A key's private half never leaves Core in any of
//! these bodies: only inside a `term.open` to the machine that connects.

use std::collections::BTreeMap;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};

use super::EndReason;
use crate::ids::{DeviceId, HostConnectionId, HostId, ProjectId, SshKeyId, TerminalId};

/// The most jump hosts in a row between a machine and a host.
pub const MAX_JUMPS: usize = 3;

/// A host (`GET /api/hosts`, and the `host.created` and `host.updated` events).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Host {
    /// Its id.
    pub id: HostId,
    /// Unique, shown everywhere; `ainkrad ssh <name>` finds it.
    pub name: String,
    /// The shelf it sits on.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group: Option<String>,
    /// The user to log in as; ssh's own default when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub user: Option<String>,
    /// A host name or an IP address.
    pub hostname: String,
    /// 1 to 65535.
    pub port: u16,
    /// How it logs in.
    pub auth: HostAuth,
    /// The host connected through first (ProxyJump); it may have its own, 3 hops at most.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub jump_host_id: Option<HostId>,
    /// Local port forwards.
    #[serde(default)]
    pub forwards: Vec<Forward>,
    /// Extra `ssh` options, from the allow-list in the contract (`Host.options`).
    #[serde(default)]
    pub options: BTreeMap<String, String>,
    /// The projects it belongs to.
    #[serde(default)]
    pub projects: Vec<ProjectId>,
    /// Free text.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notes: Option<String>,
    /// What it runs, as a hint for its icon (`ubuntu`, `macos`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub os: Option<String>,
    /// When ssh last logged in to it (took its terminal over), not when a connect started.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_connected_at: Option<Timestamp>,
    /// Whether a machine reached its port, when last checked.
    pub status: Reachability,
    /// When it was last checked.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub checked_at: Option<Timestamp>,
    /// When it was added.
    pub created_at: Timestamp,
    /// When it last changed.
    pub updated_at: Timestamp,
    /// A password is stored for it (`auth: password`); the password itself is never sent back.
    #[serde(default)]
    pub has_password: bool,
}

/// How a host logs in. With `password`, a stored password answers ssh's prompt once (see
/// [`Host::has_password`]); otherwise, or when it is wrong, the person types it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum HostAuth {
    /// The machine's own keys and its ssh-agent.
    Agent,
    /// A key Core holds.
    Key {
        /// The key.
        key_id: SshKeyId,
    },
    /// A password, typed at the prompt.
    Password,
    /// A kind this build does not know.
    #[serde(other)]
    Unknown,
}

/// A local port forward: `local_port` on the machine reaches `remote_host:remote_port` as the
/// host sees it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Forward {
    /// 1 to 65535, on the machine's loopback.
    pub local_port: u16,
    /// A host name or an IP address, from the host.
    pub remote_host: String,
    /// 1 to 65535.
    pub remote_port: u16,
}

/// Whether a machine reached a host's port.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Reachability {
    /// Its port answered.
    Reachable,
    /// It is reached through its jump hosts, whose outermost answered; it isn't dialled itself
    /// (only the last jump host can reach it).
    BehindJump,
    /// It didn't, within 3 s.
    Offline,
    /// Not checked since Core started.
    Unknown,
    /// A value this build does not know, kept as sent.
    #[serde(untagged)]
    Other(String),
}

/// An SSH key Core holds (`GET /api/ssh-keys`, and the `ssh_key.created` event).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SshKey {
    /// Its id.
    pub id: SshKeyId,
    /// Unique.
    pub name: String,
    /// ssh's name for its type, like `ssh-ed25519`.
    #[serde(rename = "type")]
    pub kind: String,
    /// The public half, one line, for `authorized_keys`.
    pub public_key: String,
    /// `SHA256:…`.
    pub fingerprint: String,
    /// It has a passphrase, which ssh asks for in the terminal.
    #[serde(default)]
    pub encrypted: bool,
    /// When it was added.
    pub created_at: Timestamp,
    /// The hosts that log in with it, or jump (at any hop) through one that does.
    #[serde(default)]
    pub used_by: Vec<HostId>,
}

/// One time a host was connected to (`GET /api/hosts/{id}/connections`): its recent sessions,
/// kept after Core removes the ended terminal. Never any output.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HostConnection {
    /// Its id.
    pub id: HostConnectionId,
    /// The host.
    pub host_id: HostId,
    /// The machine ssh ran on.
    pub runner_id: DeviceId,
    /// Its terminal: attach to it while `running`; Core removes the terminal an hour after it ends.
    pub terminal_id: TerminalId,
    /// Running or ended.
    pub state: ConnectionState,
    /// When it opened.
    pub started_at: Timestamp,
    /// When it ended.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ended_at: Option<Timestamp>,
    /// Why it ended, as the terminal's `reason`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<EndReason>,
    /// ssh's exit code.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub exit_code: Option<i32>,
    /// The signal that ended it, like `HUP`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub signal: Option<String>,
}

/// Whether a connection's terminal is still live.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ConnectionState {
    /// Its terminal runs (or its machine is offline for now).
    Running,
    /// Over.
    Ended,
    /// A value this build does not know, kept as sent.
    #[serde(untagged)]
    Other(String),
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn hosts_and_keys_match_the_contract() {
        let host: Host = serde_json::from_value(json!({
            "id": "hst_1", "name": "web", "hostname": "web.example.com", "port": 22,
            "auth": { "kind": "key", "key_id": "key_1" }, "status": "unknown",
            "created_at": "2026-12-17T10:00:00Z", "updated_at": "2026-12-17T10:00:00Z"
        }))
        .unwrap();
        assert_eq!(
            host.auth,
            HostAuth::Key {
                key_id: "key_1".to_owned().into()
            }
        );
        assert!(host.forwards.is_empty() && host.options.is_empty());
        let newer: HostAuth = serde_json::from_value(json!({ "kind": "fido" })).unwrap();
        assert_eq!(newer, HostAuth::Unknown);
        assert_eq!(
            serde_json::to_value(HostAuth::Agent).unwrap(),
            json!({ "kind": "agent" })
        );
        let key: SshKey = serde_json::from_value(json!({
            "id": "key_1", "name": "laptop", "type": "ssh-ed25519", "public_key": "ssh-ed25519 AAAA laptop",
            "fingerprint": "SHA256:x", "created_at": "2026-12-17T10:00:00Z"
        }))
        .unwrap();
        assert_eq!(key.kind, "ssh-ed25519");
        assert!(!key.encrypted && key.used_by.is_empty());
    }
}
