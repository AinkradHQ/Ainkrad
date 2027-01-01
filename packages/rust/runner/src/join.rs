//! `ainkrad machine join`: trade a one-time code for this machine's token, then save it with
//! the default config.

use std::path::PathBuf;
use std::process::Command;
use std::sync::Arc;
use std::time::Duration;

use ainkrad_protocol::api::{
    ApiError, Claim, DeviceKind, ErrorCode, LoginInfo, LoginValue, LoginVersion, Me, Paired,
};
use serde::Serialize;
use serde::de::DeserializeOwned;
use ureq::tls::{RootCerts, TlsConfig};

use crate::state::{Credentials, State};
use crate::{Error, Result};

/// What join did.
#[derive(Debug, Clone)]
pub struct Joined {
    /// The name the owner gave the Core.
    pub core_name: String,
    /// This machine, as Core sees it.
    pub device: ainkrad_protocol::api::Device,
    /// The state folder.
    pub dir: PathBuf,
    /// Whether the default `config.toml` was written (an existing one is kept).
    pub config_written: bool,
    /// The Core of a saved pairing that it no longer accepted (it removed this machine, or was reset): this join
    /// replaced it.
    pub replaced: Option<String>,
}

/// Joins the Core at `url` with `code`. `name` defaults to the host name. A saved pairing is kept (joining twice would
/// orphan its token) unless its Core refuses the token: then it is dead, and this join replaces it.
pub fn join(state: &State, url: &str, code: &str, name: Option<String>) -> Result<Joined> {
    let mut replaced = None;
    if let Some(credentials) = state.credentials()? {
        let saved = Core::new(&credentials.core_url);
        match saved.call::<serde::de::IgnoredAny>(
            "GET",
            "/api/me",
            Some(&credentials.token),
            None::<&()>,
        ) {
            Err(Error::Unauthenticated(_)) => replaced = Some(credentials.core_url),
            // Still paired, or its Core can't be asked right now: keep it.
            _ => {
                return Err(Error::AlreadyJoined {
                    core: credentials.core_url,
                    dir: state.dir().to_owned(),
                });
            }
        }
    }
    let core_url = core_url(url)?;
    let core = Core::new(&core_url);

    let paired: Paired = core.call(
        "POST",
        "/api/pair/claim",
        None,
        Some(&Claim {
            code: code.trim().to_owned(),
            name: name.unwrap_or_else(host_name),
            kind: DeviceKind::Runner,
            platform: platform(),
        }),
    )?;
    // The code is spent: save the token before anything else can fail.
    state.save_credentials(&Credentials {
        core_url: core_url.clone(),
        device_id: paired.device.id.clone(),
        token: paired.token.clone(),
        fingerprint: None,
    })?;
    let config_written = state.ensure_config()?;
    let me: Me = core.call("GET", "/api/me", Some(&paired.token), None::<&()>)?;

    Ok(Joined {
        core_name: me.core.name,
        device: me.device,
        dir: state.dir().to_owned(),
        config_written,
        replaced,
    })
}

/// Adds an agent account on Core with this machine's token, after the agent's others.
pub fn add_login(
    credentials: &Credentials,
    agent: &str,
    label: Option<&str>,
    value: &LoginValue,
) -> Result<LoginInfo> {
    let mut body = serde_json::to_value(value).map_err(|e| Error::Login(e.to_string()))?;
    body["agent"] = agent.into();
    if let Some(label) = label {
        body["label"] = label.into();
    }
    let core = Core::new(&credentials.core_url);
    core.call(
        "POST",
        "/api/runner/logins",
        Some(&credentials.token),
        Some(&body),
    )
}

/// Sends back a copy of account `id` the agent refreshed, from version `base_version`: refused
/// (409) when Core holds a newer one. Returns the new version.
pub fn refresh_login(
    credentials: &Credentials,
    id: &str,
    value: &LoginValue,
    base_version: u64,
) -> Result<u64> {
    let mut body = serde_json::to_value(value).map_err(|e| Error::Login(e.to_string()))?;
    body["base_version"] = base_version.into();
    let core = Core::new(&credentials.core_url);
    let stored: LoginVersion = core.call(
        "PUT",
        &format!("/api/runner/logins/{id}"),
        Some(&credentials.token),
        Some(&body),
    )?;
    Ok(stored.version)
}

/// Leaves the Core: it forgets this machine, and the state folder is deleted, worktrees
/// included. Returns the Core's address. Stop the service first: it would recreate the folder.
pub fn leave(state: &State) -> Result<String> {
    let credentials = state.credentials()?.ok_or(Error::NotJoined)?;
    let core = Core::new(&credentials.core_url);
    match core.call::<serde::de::IgnoredAny>(
        "DELETE",
        "/api/me",
        Some(&credentials.token),
        None::<&()>,
    ) {
        // Core already removed it (401): there is nothing left to tell it.
        Ok(_) | Err(Error::Core(_) | Error::NotFound(_) | Error::Unauthenticated(_)) => {}
        // Unreachable: keep the token, so a later `leave` can still remove it from Core.
        Err(error) => return Err(error),
    }
    match std::fs::remove_dir_all(state.dir()) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(Error::Io {
            path: state.dir().to_owned(),
            source: e,
        }),
        _ => Ok(credentials.core_url),
    }
}

/// `url` without a trailing `/`, if it is http(s).
pub fn core_url(url: &str) -> Result<String> {
    let url = url.trim().trim_end_matches('/');
    let rest = url
        .strip_prefix("https://")
        .or_else(|| url.strip_prefix("http://"));
    match rest {
        Some(host) if !host.is_empty() => Ok(url.to_owned()),
        _ => Err(Error::BadUrl(url.to_owned())),
    }
}

/// HTTPS with the system's trusted certificates: every download the machine makes.
pub(crate) fn tls_config() -> TlsConfig {
    TlsConfig::builder()
        .root_certs(RootCerts::PlatformVerifier)
        .unversioned_rustls_crypto_provider(Arc::new(rustls::crypto::aws_lc_rs::default_provider()))
        .build()
}

/// OS and architecture as the API names them: `macos-arm64`, `linux-x64`.
pub fn platform() -> String {
    let arch = match std::env::consts::ARCH {
        "aarch64" => "arm64",
        "x86_64" => "x64",
        other => other,
    };
    format!("{}-{arch}", std::env::consts::OS)
}

/// This computer's memory in MB: `MemTotal` on Linux, `hw.memsize` on macOS; `None` if unread.
pub fn memory_mb() -> Option<u64> {
    if cfg!(target_os = "linux") {
        let text = std::fs::read_to_string("/proc/meminfo").ok()?;
        let line = text.lines().find(|l| l.starts_with("MemTotal:"))?;
        let kb: u64 = line.split_whitespace().nth(1)?.parse().ok()?;
        return Some(kb / 1024);
    }
    let out = Command::new("sysctl")
        .args(["-n", "hw.memsize"])
        .output()
        .ok()?;
    let bytes: u64 = String::from_utf8_lossy(&out.stdout).trim().parse().ok()?;
    Some(bytes / (1024 * 1024))
}

/// The memory a new process could still get, in MB, and whether the computer is short of it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MemoryNow {
    /// What a new process could still get.
    pub free_mb: u64,
    /// The computer is short of memory.
    pub low: bool,
}

/// This computer's memory right now; `None` if unread. Linux: `MemAvailable`, low under a tenth of
/// `MemTotal`. macOS: the pages a process can get without swapping, low when the system itself
/// reports memory pressure (swap in use says nothing there: it stays used long after).
pub fn memory_now() -> Option<MemoryNow> {
    if cfg!(target_os = "linux") {
        return linux_memory(&std::fs::read_to_string("/proc/meminfo").ok()?);
    }
    let said = |program: &str, args: &[&str]| {
        let out = Command::new(program).args(args).output().ok()?;
        Some(String::from_utf8_lossy(&out.stdout).into_owned())
    };
    mac_memory(
        &said("vm_stat", &[])?,
        &said("sysctl", &["-n", "kern.memorystatus_vm_pressure_level"])?,
    )
}

fn linux_memory(meminfo: &str) -> Option<MemoryNow> {
    let kb = |key: &str| -> Option<u64> {
        let line = meminfo.lines().find(|l| l.starts_with(key))?;
        line.split_whitespace().nth(1)?.parse().ok()
    };
    let (total, free) = (kb("MemTotal:")?, kb("MemAvailable:")?);
    Some(MemoryNow {
        free_mb: free / 1024,
        low: free < total / 10,
    })
}

/// `vm_stat`'s free, inactive, speculative and purgeable pages; pressure level 1 is normal, 2 a
/// warning, 4 critical.
fn mac_memory(vm_stat: &str, pressure: &str) -> Option<MemoryNow> {
    let page: u64 = (vm_stat.split("page size of ").nth(1)?)
        .split_whitespace()
        .next()?
        .parse()
        .ok()?;
    let pages: u64 = (vm_stat.lines())
        .filter(|line| {
            [
                "Pages free",
                "Pages inactive",
                "Pages speculative",
                "Pages purgeable",
            ]
            .iter()
            .any(|key| line.starts_with(key))
        })
        .filter_map(|line| {
            line.rsplit(' ')
                .next()?
                .trim_end_matches('.')
                .parse::<u64>()
                .ok()
        })
        .sum();
    Some(MemoryNow {
        free_mb: pages * page / (1024 * 1024),
        low: pressure.trim().parse::<u32>().ok()? >= 2,
    })
}

/// Under this much memory a machine starts with one slot, and the Mac says it is low.
pub const SMALL_MEMORY_MB: u64 = 2048;

/// This computer's name, without `.local`; `Machine` if it has none.
pub fn host_name() -> String {
    Command::new("hostname")
        .output()
        .ok()
        .and_then(|out| String::from_utf8(out.stdout).ok())
        .map(|name| name.trim().trim_end_matches(".local").to_owned())
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| "Machine".to_owned())
}

/// Core's REST API: the few calls a machine makes outside its link, and the CLI's calls.
pub struct Core {
    url: String,
    agent: ureq::Agent,
}

impl Core {
    /// A client for the Core at `url` (already checked with [`core_url`]).
    pub fn new(url: &str) -> Self {
        let agent = ureq::Agent::config_builder()
            .tls_config(tls_config())
            .http_status_as_error(false)
            .timeout_global(Some(Duration::from_secs(30)))
            .build()
            .into();
        Self {
            url: url.to_owned(),
            agent,
        }
    }

    /// Core's address.
    pub fn url(&self) -> &str {
        &self.url
    }

    /// Opens the live event stream (`GET /api/events/stream`), from the next event, with no
    /// time limit. Read it with [`BufRead::lines`].
    pub fn stream(&self, token: &str) -> Result<impl std::io::BufRead + use<>> {
        let uri = format!("{}/api/events/stream", self.url);
        let response = self
            .agent
            .get(&uri)
            .header("authorization", format!("Bearer {token}"))
            .config()
            .timeout_global(None)
            .build()
            .call()
            .map_err(|e| Error::Unreachable {
                url: self.url.clone(),
                reason: e.to_string(),
            })?;
        if !response.status().is_success() {
            return Err(Error::Core(format!(
                "the event stream answered {}",
                response.status()
            )));
        }
        Ok(std::io::BufReader::new(response.into_body().into_reader()))
    }

    /// Sends `body` as JSON and reads the answer as `T`, or Core's error message.
    pub fn call<T: DeserializeOwned>(
        &self,
        method: &str,
        path: &str,
        token: Option<&str>,
        body: Option<&impl Serialize>,
    ) -> Result<T> {
        let (status, text) = self.send(method, path, token, &[], body)?;
        let unreachable = |reason: String| Error::Unreachable {
            url: self.url.clone(),
            reason,
        };
        if (200..300).contains(&status) {
            // 204 has no body.
            let text = if text.is_empty() { "null" } else { &text };
            return serde_json::from_str(text).map_err(|_| {
                unreachable(format!(
                    "{path} answered with something that isn't Core's API"
                ))
            });
        }
        match serde_json::from_str::<ApiError>(&text) {
            Ok(error) if error.error.code == ErrorCode::Unauthenticated => Err(
                Error::Unauthenticated(format!("Core said: {}", error.error.message)),
            ),
            Ok(error) if error.error.code == ErrorCode::NotFound => {
                Err(Error::NotFound(error.error.message))
            }
            Ok(error) => Err(Error::Core(error.error.message)),
            Err(_) => Err(unreachable(format!(
                "{path} answered {status}; is this a Core?"
            ))),
        }
    }

    /// Sends `body` as JSON, with `headers`, and returns the status and the answer's text,
    /// whatever the status.
    pub fn send(
        &self,
        method: &str,
        path: &str,
        token: Option<&str>,
        headers: &[(&str, &str)],
        body: Option<&impl Serialize>,
    ) -> Result<(u16, String)> {
        let unreachable = |reason: String| Error::Unreachable {
            url: self.url.clone(),
            reason,
        };
        let uri = format!("{}{path}", self.url);
        let mut response = match (method, body) {
            ("GET", _) => with_headers(self.agent.get(&uri), token, headers).call(),
            ("DELETE", _) => with_headers(self.agent.delete(&uri), token, headers).call(),
            ("PUT", Some(body)) => {
                with_headers(self.agent.put(&uri), token, headers).send_json(body)
            }
            ("PATCH", Some(body)) => {
                with_headers(self.agent.patch(&uri), token, headers).send_json(body)
            }
            (_, Some(body)) => with_headers(self.agent.post(&uri), token, headers).send_json(body),
            (_, None) => with_headers(self.agent.post(&uri), token, headers).send_empty(),
        }
        .map_err(|e| unreachable(e.to_string()))?;
        let text = response
            .body_mut()
            .read_to_string()
            .map_err(|e| unreachable(e.to_string()))?;
        Ok((response.status().as_u16(), text))
    }
}

/// `s` for a query string: everything but unreserved characters percent-encoded.
pub fn encoded(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                (b as char).to_string()
            }
            _ => format!("%{b:02X}"),
        })
        .collect()
}

fn with_headers<B>(
    request: ureq::RequestBuilder<B>,
    token: Option<&str>,
    headers: &[(&str, &str)],
) -> ureq::RequestBuilder<B> {
    let request = match token {
        Some(token) => request.header("authorization", format!("Bearer {token}")),
        None => request,
    };
    headers.iter().fold(request, |request, (name, value)| {
        request.header(*name, *value)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn core_addresses_are_checked_and_trimmed() {
        assert_eq!(
            core_url(" https://core.example/ ").unwrap(),
            "https://core.example"
        );
        assert_eq!(
            core_url("http://127.0.0.1:7420").unwrap(),
            "http://127.0.0.1:7420"
        );
        assert!(core_url("core.example").is_err());
        assert!(core_url("https://").is_err());
    }

    #[test]
    fn queries_are_encoded() {
        assert_eq!(
            encoded("roll back \"now\"&é"),
            "roll%20back%20%22now%22%26%C3%A9"
        );
    }

    #[test]
    fn memory_is_read() {
        assert!(memory_mb().is_some_and(|mb| mb > 0));
        assert!(memory_now().is_some_and(|now| now.free_mb > 0));
    }

    #[test]
    fn memory_now_is_read_from_what_each_system_says() {
        let meminfo = "MemTotal:       16000000 kB\nMemFree:          200000 kB\nMemAvailable:    1024000 kB\n";
        let now = linux_memory(meminfo).unwrap();
        assert_eq!((now.free_mb, now.low), (1000, true));
        assert!(
            !linux_memory(&meminfo.replace("1024000", "8192000"))
                .unwrap()
                .low
        );

        let vm_stat = "Mach Virtual Memory Statistics: (page size of 16384 bytes)\n\
            Pages free:                                     5467.\n\
            Pages active:                                 283929.\n\
            Pages inactive:                               298633.\n\
            Pages speculative:                              1195.\n\
            Pages wired down:                             173899.\n\
            Pages purgeable:                                3129.\n";
        // (5467 + 298633 + 1195 + 3129) pages of 16 KB.
        let now = mac_memory(vm_stat, "1\n").unwrap();
        assert_eq!((now.free_mb, now.low), (4819, false));
        assert!(mac_memory(vm_stat, "2\n").unwrap().low);
        assert!(mac_memory("nothing", "1").is_none());
    }

    #[test]
    fn platforms_use_the_api_names() {
        let platform = platform();
        assert!(
            ["macos-arm64", "macos-x64", "linux-arm64", "linux-x64"].contains(&platform.as_str())
        );
    }
}
