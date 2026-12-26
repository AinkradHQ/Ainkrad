//! `host.check`: whether this machine reaches a host's port, for its reachable dot. `host.keys`:
//! the host's SSH keys before a first connect, and trusting them (the fingerprint card).

use std::time::Duration;

use ainkrad_protocol::link::{HostKey, HostKeysReply, Up};
use serde_json::json;
use tokio::net::TcpStream;
use tokio::time::timeout;

/// A host whose port doesn't answer within this is offline (DNS included).
const WITHIN: Duration = Duration::from_secs(3);

/// Tries a TCP connection to `host:port`; the reply says `{reachable}`.
pub async fn check(req: u64, host: &str, port: u16) -> Up {
    let reachable = matches!(
        timeout(WITHIN, TcpStream::connect((host, port))).await,
        Ok(Ok(_))
    );
    Up::Reply {
        req,
        ok: true,
        data: Some(json!({ "reachable": reachable })),
        error: None,
        code: None,
    }
}

/// How long a key scan waits for the host.
const SCAN_SECONDS: &str = "5";

/// `host.keys`: known already, else the scanned keys' fingerprints; with `trust`, adds the keys
/// scanned now whose fingerprints are in it to `~/.ssh/known_hosts`.
pub async fn keys(req: u64, host: &str, port: u16, trust: &[String]) -> Up {
    let reply = |known: bool, keys: Vec<HostKey>| Up::Reply {
        req,
        ok: true,
        data: serde_json::to_value(HostKeysReply { known, keys }).ok(),
        error: None,
        code: None,
    };
    let refuse = |error: &str| Up::Reply {
        req,
        ok: false,
        data: None,
        error: Some(error.to_owned()),
        code: None,
    };
    // A name ssh would read as an option, or two words: never handed to ssh-keyscan.
    if host.is_empty() || host.starts_with('-') || host.chars().any(char::is_whitespace) {
        return refuse("That host name can't be checked.");
    }
    if trust.is_empty() && known(host, port).await {
        return reply(true, Vec::new());
    }
    let scanned = scan(host, port).await;
    let mut keys = Vec::new();
    for line in &scanned {
        if let Some(key) = fingerprint(line).await {
            keys.push((line.clone(), key));
        }
    }
    if keys.is_empty() {
        return refuse(
            "The host didn't show its SSH keys. Check that it is on and its port is right.",
        );
    }
    if trust.is_empty() {
        let shown = (keys.iter())
            .map(|(_, (kind, fp))| HostKey {
                kind: kind.clone(),
                fingerprint: fp.clone(),
            })
            .collect();
        return reply(false, shown);
    }
    let trusted: Vec<&str> = (keys.iter())
        .filter(|(_, (_, fp))| trust.contains(fp))
        .map(|(line, _)| line.as_str())
        .collect();
    if trusted.is_empty() {
        return refuse("The host's keys changed since you looked. Check them again.");
    }
    match remember(&trusted) {
        Ok(()) => reply(true, Vec::new()),
        Err(why) => refuse(&format!("Couldn't save the host's keys: {why}")),
    }
}

/// `host` or `[host]:port`, as `known_hosts` writes it.
fn target(host: &str, port: u16) -> String {
    if port == 22 {
        host.to_owned()
    } else {
        format!("[{host}]:{port}")
    }
}

async fn known(host: &str, port: u16) -> bool {
    let out = tokio::process::Command::new("ssh-keygen")
        .arg("-F")
        .arg(target(host, port))
        .output()
        .await;
    out.is_ok_and(|out| out.status.success() && !out.stdout.is_empty())
}

/// The host's keys as `known_hosts` lines.
async fn scan(host: &str, port: u16) -> Vec<String> {
    let out = tokio::process::Command::new("ssh-keyscan")
        .args(["-T", SCAN_SECONDS, "-p", &port.to_string(), "--", host])
        .output()
        .await;
    let Ok(out) = out else { return Vec::new() };
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter(|line| !line.trim().is_empty() && !line.starts_with('#'))
        .map(str::to_owned)
        .collect()
}

/// A `known_hosts` line's key type and SHA256 fingerprint, from `ssh-keygen -lf -`.
async fn fingerprint(line: &str) -> Option<(String, String)> {
    use tokio::io::AsyncWriteExt;
    let mut child = tokio::process::Command::new("ssh-keygen")
        .args(["-l", "-f", "-"])
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .spawn()
        .ok()?;
    let mut stdin = child.stdin.take()?;
    stdin.write_all(format!("{line}\n").as_bytes()).await.ok()?;
    drop(stdin);
    let out = child.wait_with_output().await.ok()?;
    parse_fingerprint(&String::from_utf8_lossy(&out.stdout))
}

/// `256 SHA256:abc host (ED25519)` → `("ED25519", "SHA256:abc")`.
fn parse_fingerprint(said: &str) -> Option<(String, String)> {
    let line = said.lines().next()?;
    let fp = line
        .split_whitespace()
        .nth(1)
        .filter(|fp| fp.starts_with("SHA256:"))?;
    let kind = line
        .rsplit_once('(')
        .map(|(_, k)| k.trim_end_matches(')').to_owned())?;
    Some((kind, fp.to_owned()))
}

/// Appends the lines to `~/.ssh/known_hosts`, making `~/.ssh` (0700) when it isn't there.
fn remember(lines: &[&str]) -> std::io::Result<()> {
    use std::io::Write;
    use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
    let home = std::env::var_os("HOME").ok_or_else(|| std::io::Error::other("no home folder"))?;
    let dir = std::path::Path::new(&home).join(".ssh");
    std::fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&dir)?;
    let mut file = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .mode(0o600)
        .open(dir.join("known_hosts"))?;
    for line in lines {
        writeln!(file, "{line}")?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fingerprints_and_targets_read_as_ssh_writes_them() {
        assert_eq!(
            parse_fingerprint("256 SHA256:AbC+/1 example.dev (ED25519)\n"),
            Some(("ED25519".into(), "SHA256:AbC+/1".into()))
        );
        assert_eq!(parse_fingerprint("not a key"), None);
        assert_eq!(target("example.dev", 22), "example.dev");
        assert_eq!(target("example.dev", 2222), "[example.dev]:2222");
    }

    #[tokio::test]
    async fn a_name_that_reads_as_an_option_is_refused() {
        assert!(matches!(
            keys(1, "-oProxyCommand=x", 22, &[]).await,
            Up::Reply { ok: false, .. }
        ));
        assert!(matches!(
            keys(2, "a b", 22, &[]).await,
            Up::Reply { ok: false, .. }
        ));
    }

    #[tokio::test]
    async fn an_open_port_is_reachable_and_a_closed_one_isnt() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let open = listener.local_addr().unwrap().port();
        let reachable = |up: Up| match up {
            Up::Reply { data: Some(d), .. } => d["reachable"].as_bool().unwrap(),
            other => panic!("{other:?}"),
        };
        assert!(reachable(check(1, "127.0.0.1", open).await));
        // Bound but not listening: refused, and held, so a parallel test can't take the port in between.
        let held = tokio::net::TcpSocket::new_v4().unwrap();
        held.bind("127.0.0.1:0".parse().unwrap()).unwrap();
        let closed = held.local_addr().unwrap().port();
        assert!(!reachable(check(2, "127.0.0.1", closed).await));
        drop(listener);
        assert!(!reachable(check(3, "no-such-host.invalid", 22).await));
    }
}
