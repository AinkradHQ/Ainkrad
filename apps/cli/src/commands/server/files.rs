//! What `ainkrad core install` writes on a server: the paths, and the text of each file.

/// The binaries' folder, root's own.
pub const OPT: &str = "/opt/ainkrad";
pub const BIN: &str = "/opt/ainkrad/bin/ainkrad-core";
/// The binary an update replaced.
pub const PREVIOUS: &str = "/opt/ainkrad/bin/ainkrad-core.previous";
/// The `ainkrad` command, on everyone's PATH and sudo's.
pub const CLI: &str = "/usr/local/bin/ainkrad";
/// Core's folder: `.env` and `storage/` (its backups).
pub const HOME: &str = "/var/lib/ainkrad";
pub const ENV: &str = "/var/lib/ainkrad/.env";
pub const BACKUPS: &str = "/var/lib/ainkrad/storage/backups";
/// The system user Core runs as, its database role and its database: peer auth needs one name.
pub const USER: &str = "ainkrad";
pub const UNIT: &str = "ainkrad-core.service";
pub const UNIT_FILE: &str = "/etc/systemd/system/ainkrad-core.service";
pub const CADDYFILE: &str = "/etc/caddy/Caddyfile";
pub const SITE: &str = "/etc/caddy/ainkrad-core.caddy";
/// The one line added to the Caddyfile.
pub const IMPORT: &str = "import /etc/caddy/ainkrad-core.caddy";
/// The port Core listens on, on this box behind Caddy.
pub const PORT: u16 = 7420;

/// Core on this box, behind Caddy.
pub fn local() -> String {
    format!("http://127.0.0.1:{PORT}")
}

/// The systemd unit. Core reads `/`, writes only its own folder, and can't change its own `.env`.
pub fn unit() -> String {
    format!(
        "# Written by `ainkrad core install`, which overwrites it.
[Unit]
Description=Ainkrad Core
Wants=postgresql.service
After=network.target postgresql.service
# Keep trying: Postgres may take a while after a reboot.
StartLimitIntervalSec=0

[Service]
User={USER}
Group={USER}
WorkingDirectory={HOME}
ExecStart={BIN} serve
Restart=on-failure
RestartSec=3
TimeoutStopSec=30
UMask=0077
NoNewPrivileges=yes
CapabilityBoundingSet=
ProtectSystem=strict
ReadWritePaths={HOME}
ReadOnlyPaths={ENV}
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectClock=yes
ProtectHostname=yes
ProtectKernelLogs=yes
ProtectKernelModules=yes
ProtectKernelTunables=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service

[Install]
WantedBy=multi-user.target
"
    )
}

/// Core's site in Caddy. `internal`: a certificate from Caddy's own authority.
pub fn site(domain: &str, internal: bool) -> String {
    let tls = if internal {
        "\ttls internal"
    } else {
        "\t# Over 443 only (TLS-ALPN): port 80 may be closed.
\ttls {
\t\tissuer acme {
\t\t\tdisable_http_challenge
\t\t}
\t}"
    };
    format!(
        "# Ainkrad Core. Written by `ainkrad core install`, which overwrites it.
{domain} {{
{tls}
\treverse_proxy 127.0.0.1:{PORT} {{
\t\t# Event streams go out as they come.
\t\tflush_interval -1
\t}}
}}
"
    )
}

/// The Caddyfile with Core's import line, added at the end unless it is there.
pub fn with_import(caddyfile: &str) -> String {
    if caddyfile.lines().any(|line| line.trim() == IMPORT) {
        return caddyfile.to_owned();
    }
    let gap = if caddyfile.is_empty() { "" } else { "\n" };
    format!("{}{gap}{IMPORT}\n", ended(caddyfile))
}

/// The Caddyfile as it was before [`with_import`].
pub fn without_import(caddyfile: &str) -> String {
    let kept = caddyfile.replace(&format!("\n\n{IMPORT}\n"), "\n");
    kept.lines()
        .filter(|line| line.trim() != IMPORT)
        .map(|line| format!("{line}\n"))
        .collect()
}

fn ended(text: &str) -> String {
    if text.is_empty() || text.ends_with('\n') {
        text.to_owned()
    } else {
        format!("{text}\n")
    }
}

/// Core's settings on a server, for a first install.
pub fn env(domain: &str, key: &str) -> String {
    format!(
        "# Ainkrad Core's settings, from `ainkrad core install`. After an edit:
#   sudo systemctl restart ainkrad-core
APP_ENV=production
APP_DEBUG=false
# Encrypts the stored logins, SSH keys and host passwords. Without it a backup can't bring them
# back: keep a copy somewhere safe.
APP_KEY={key}
APP_URL=https://{domain}
DATABASE_URL=postgres://{USER}@localhost/{USER}?host=/var/run/postgresql
SERVER_HOST=127.0.0.1
SERVER_PORT={PORT}
CORE_NAME=\"Ainkrad\"
CORE_DISCOVERABLE=false
BACKUP_KEEP=7
BACKUP_HOUR=3
"
    )
}

/// A line's setting name and raw value; an `export ` before the name doesn't count.
fn name_value(line: &str) -> Option<(&str, &str)> {
    let (name, value) = line.trim().split_once('=')?;
    Some((name.trim_start_matches("export ").trim(), value))
}

/// A setting's value, quotes taken off; the last one wins.
pub fn setting(env: &str, key: &str) -> Option<String> {
    let line = env.lines().rev().find_map(|line| {
        name_value(line).and_then(|(name, value)| (name == key).then_some(value))
    })?;
    let value = line.trim().trim_matches(['"', '\'']);
    (!value.is_empty()).then(|| value.to_owned())
}

/// `env` with one setting changed, the rest as the owner left it.
pub fn with_setting(env: &str, key: &str, value: &str) -> String {
    let line = format!("{key}={value}");
    let mut found = false;
    let mut lines: Vec<String> = env
        .lines()
        .map(|old| {
            if name_value(old).is_some_and(|(name, _)| name == key) {
                found = true;
                line.clone()
            } else {
                old.to_owned()
            }
        })
        .collect();
    if !found {
        lines.push(line);
    }
    lines.join("\n") + "\n"
}

/// The domain Core's `.env` says it is reached at.
pub fn app_domain(env: &str) -> Option<String> {
    let url = setting(env, "APP_URL")?;
    url.strip_prefix("https://").map(str::to_owned)
}

/// The host name people reach Core at. It goes into Caddy's config and Core's settings, so
/// nothing but a plain name passes.
pub fn domain(text: &str) -> Result<String, String> {
    let name = text.trim().trim_end_matches('.').to_ascii_lowercase();
    let label = |label: &str| {
        !label.is_empty()
            && label.len() <= 63
            && !label.starts_with('-')
            && !label.ends_with('-')
            && label.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
    };
    if name.len() <= 253 && name.contains('.') && name.split('.').all(label) {
        Ok(name)
    } else {
        Err(format!(
            "`{text}` isn't a domain: give only the name, like core.example.com"
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_plain_name_is_a_domain() {
        assert_eq!(domain("Core.Example.com.").unwrap(), "core.example.com");
        for bad in [
            "https://core.example.com",
            "core.example.com/x",
            "core.example.com {",
            "core example.com",
            "core.example.com:443",
            "core\n.example.com",
            "-x.example.com",
            "localhost",
            "a..b",
            "",
        ] {
            assert!(domain(bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn the_caddyfile_gets_one_line_and_gives_it_back() {
        for before in [
            "",
            ":80 {\n\tfile_server\n}\n",
            "example.com {\n}\n\n# end\n",
        ] {
            let with = with_import(before);
            assert!(with.starts_with(before) && with.ends_with(&format!("{IMPORT}\n")));
            assert_eq!(with_import(&with), with);
            assert_eq!(without_import(&with), before);
        }
        // Moved by the owner: still taken out alone.
        assert_eq!(
            without_import(&format!("{IMPORT}\na.com {{\n}}\n")),
            "a.com {\n}\n"
        );
    }

    #[test]
    fn a_setting_changes_alone() {
        let env = env("core.example.com", "base64:abc=");
        assert_eq!(setting(&env, "APP_KEY").unwrap(), "base64:abc=");
        assert_eq!(setting(&env, "CORE_NAME").unwrap(), "Ainkrad");
        assert_eq!(setting(&env, "APP_PREVIOUS_KEYS"), None);
        let moved = with_setting(&env, "APP_URL", "https://b.example.com");
        assert_eq!(setting(&moved, "APP_URL").unwrap(), "https://b.example.com");
        assert_eq!(moved.lines().count(), env.lines().count());
        let added = with_setting(&moved, "APP_PREVIOUS_KEYS", "base64:old=");
        assert_eq!(setting(&added, "APP_PREVIOUS_KEYS").unwrap(), "base64:old=");
        assert_eq!(setting(&added, "APP_KEY"), setting(&env, "APP_KEY"));
    }

    #[test]
    fn an_exported_setting_is_read_and_changed_alike() {
        let env = "export APP_URL=\"https://a.example.com\"\nAPP_KEY=k\n";
        assert_eq!(setting(env, "APP_URL").unwrap(), "https://a.example.com");
        assert_eq!(app_domain(env).unwrap(), "a.example.com");
        let moved = with_setting(env, "APP_URL", "https://b.example.com");
        assert_eq!(moved, "APP_URL=https://b.example.com\nAPP_KEY=k\n");
    }

    #[test]
    fn the_site_proxies_streams_and_asks_for_no_port_80() {
        let public = site("core.example.com", false);
        assert!(public.contains("core.example.com {\n"));
        assert!(public.contains("disable_http_challenge"));
        assert!(public.contains("reverse_proxy 127.0.0.1:7420 {"));
        assert!(public.contains("flush_interval -1"));
        assert!(site("core.test", true).contains("\ttls internal\n"));
    }
}
