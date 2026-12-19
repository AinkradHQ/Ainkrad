//! The `ssh` a host's terminal runs: an argument vector, never a shell string. Every value from
//! a person is checked here (and at the API's boundary, with the same functions), so nothing
//! reaches ssh as an option it didn't ask for.
//!
//! Jump hosts go in a per-terminal config file (`-F …/ssh_config -J ainkrad-jump-1`), not in
//! `-J user@host:port`: ssh gives a jump hop only `-F` (and `-v`) from its own command line,
//! never `-i` or `-o`, so a jump host's key and options can only reach it through a config file.
//! Each hop's block names the next (`ProxyJump`), up to [`MAX_JUMPS`]. The file then includes the
//! machine user's and the system's config, so everything else behaves as without `-F`. It and
//! the keys go in the terminal's private folder, named by [`FILES`], which the machine turns into
//! its absolute path; ssh itself runs in the user's home folder.

use std::collections::BTreeMap;
use std::net::Ipv6Addr;

use ainkrad_protocol::api::{Forward, Host, HostAuth, MAX_JUMPS};
use ainkrad_protocol::link::term::{ASKPASS_FILE, EXEC_PROGRAM, Exec, ExecFile, FILES};

/// Whether a value is one an option takes.
type Takes = fn(&str) -> bool;

/// The `-o` options a host may set, and the values each takes.
const OPTIONS: &[(&str, Takes)] = &[
    ("ConnectTimeout", |v| number(v, 1, 600)),
    ("ServerAliveInterval", |v| number(v, 0, 3600)),
    ("ServerAliveCountMax", |v| number(v, 1, 100)),
    ("StrictHostKeyChecking", |v| {
        matches!(v, "ask" | "accept-new")
    }),
    ("Compression", |v| matches!(v, "yes" | "no")),
];

/// A whole number from `min` to `max`, written plainly (no sign, no leading zero).
fn number(value: &str, min: u32, max: u32) -> bool {
    value
        .parse::<u32>()
        .is_ok_and(|n| (min..=max).contains(&n) && n.to_string() == value)
}

/// A DNS name, an IPv4 address or an IPv6 address.
pub fn hostname(value: &str) -> Result<(), &'static str> {
    let plain = value.len() <= 253
        && value.starts_with(|c: char| c.is_ascii_alphanumeric())
        && value
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || ".-_".contains(c));
    if plain || value.parse::<Ipv6Addr>().is_ok() {
        Ok(())
    } else {
        Err("Use a host name like server.example.com, or an IP address.")
    }
}

/// A user name: letters, digits, `.`, `-` and `_`, not starting with `-`.
pub fn user(value: &str) -> Result<(), &'static str> {
    let ok = (1..=64).contains(&value.len())
        && !value.starts_with('-')
        && value
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "._-".contains(c));
    ok.then_some(())
        .ok_or("Use a user name of letters, digits, ., - and _, not starting with -.")
}

/// One allow-listed `-o` option.
pub fn option(key: &str, value: &str) -> Result<(), String> {
    match OPTIONS.iter().find(|(name, _)| *name == key) {
        None => Err(format!(
            "{key} isn't an option Ainkrad passes to ssh. Use one of: {}.",
            OPTIONS
                .iter()
                .map(|(n, _)| *n)
                .collect::<Vec<_>>()
                .join(", ")
        )),
        Some((_, ok)) if !ok(value) => Err(format!("{value:?} isn't a value {key} takes.")),
        Some(_) => Ok(()),
    }
}

/// A host's own login, as its terminal needs it.
pub struct Login<'a> {
    pub host: &'a Host,
    /// Its key's OpenSSH private key, for `auth: key`.
    pub key: Option<&'a str>,
    /// Its stored password, for `auth: password`: the machine's askpass answers with it once.
    pub password: Option<&'a str>,
}

/// The `ssh` to run for `target`, through `jumps`: its jump host, that one's, and so on.
pub fn command(target: &Login<'_>, jumps: &[Login<'_>]) -> Result<Exec, String> {
    if jumps.len() > MAX_JUMPS {
        return Err(format!("A host is at most {MAX_JUMPS} jumps away."));
    }
    let host = target.host;
    check(host)?;
    let mut args = vec!["-p".to_owned(), host.port.to_string()];
    if let Some(user) = &host.user {
        args.extend(["-l".to_owned(), user.clone()]);
    }
    let mut files = Vec::new();
    args.extend(
        login(target, "key", &mut files)?
            .into_iter()
            .flat_map(|o| match o {
                Line::Identity(file) => ["-i".to_owned(), format!("{FILES}/{file}")],
                Line::Option(k, v) => ["-o".into(), format!("{k}={v}")],
            }),
    );
    if !jumps.is_empty() {
        let config = config(jumps, &mut files)?;
        files.push(file("ssh_config", config));
        args.extend([
            "-F".into(),
            format!("{FILES}/ssh_config"),
            "-J".into(),
            jump(1),
        ]);
    }
    for forward in host.forwards.iter() {
        args.extend(["-L".to_owned(), local_forward(forward)?]);
    }
    for (key, value) in host.options.iter() {
        args.extend(["-o".to_owned(), format!("{key}={value}")]);
    }
    // `--`: whatever follows is the host, never an option.
    args.extend(["--".to_owned(), host.hostname.clone()]);
    // ssh's first password prompt is answered with it; later tries (3 in all) are typed. No
    // proxy of the machine user's own ssh config may run: its ssh would inherit the askpass,
    // and another server would be offered the password. A command-line option wins over config.
    let password = target.password.filter(|_| host.auth == HostAuth::Password);
    if let Some(password) = password {
        files.push(file(ASKPASS_FILE, password.to_owned()));
        let at = args.len() - 2;
        let off = ["-o", "ProxyJump=none", "-o", "ProxyCommand=none"].map(String::from);
        args.splice(at..at, off);
    }
    Ok(Exec {
        program: EXEC_PROGRAM.into(),
        args,
        files,
        askpass: password.is_some(),
    })
}

/// The `n`th jump host's name in the config file, 1 nearest the target.
fn jump(n: usize) -> String {
    format!("ainkrad-jump-{n}")
}

/// What a login adds: its key (written to that file) or the option that turns keys off.
enum Line {
    Identity(String),
    Option(&'static str, &'static str),
}

fn login(login: &Login<'_>, name: &str, files: &mut Vec<ExecFile>) -> Result<Vec<Line>, String> {
    Ok(match login.host.auth {
        HostAuth::Agent | HostAuth::Unknown => vec![],
        HostAuth::Password => vec![Line::Option("PubkeyAuthentication", "no")],
        HostAuth::Key { .. } => {
            let key = login
                .key
                .ok_or_else(|| format!("{}'s key is gone: pick another.", login.host.name))?;
            let mut content = key.to_owned();
            if !content.ends_with('\n') {
                content.push('\n');
            }
            files.push(file(name, content));
            vec![
                Line::Identity(name.into()),
                Line::Option("IdentitiesOnly", "yes"),
            ]
        }
    })
}

/// The config file that names each jump host, then defers to the usual configs.
fn config(jumps: &[Login<'_>], files: &mut Vec<ExecFile>) -> Result<String, String> {
    let mut lines = Vec::new();
    for (i, jump) in jumps.iter().enumerate() {
        let (n, host) = (i + 1, jump.host);
        check(host)?;
        lines.extend([
            format!("Host {}", self::jump(n)),
            format!("  HostName {}", host.hostname),
            format!("  Port {}", host.port),
        ]);
        if let Some(user) = &host.user {
            lines.push(format!("  User {user}"));
        }
        for line in login(jump, &format!("jump_key_{n}"), files)? {
            lines.push(match line {
                Line::Identity(file) => format!("  IdentityFile \"{FILES}/{file}\""),
                Line::Option(k, v) => format!("  {k} {v}"),
            });
        }
        if n < jumps.len() {
            lines.push(format!("  ProxyJump {}", self::jump(n + 1)));
        }
        lines.extend(host.options.iter().map(|(k, v)| format!("  {k} {v}")));
    }
    lines.extend(
        [
            "Match all",
            "  Include ~/.ssh/config",
            "  Include /etc/ssh/ssh_config",
        ]
        .map(String::from),
    );
    Ok(lines.join("\n") + "\n")
}

fn local_forward(forward: &Forward) -> Result<String, String> {
    if forward.local_port == 0 || forward.remote_port == 0 {
        return Err("A port is a number from 1 to 65535.".into());
    }
    hostname(&forward.remote_host)?;
    let remote = if forward.remote_host.contains(':') {
        format!("[{}]", forward.remote_host)
    } else {
        forward.remote_host.clone()
    };
    Ok(format!(
        "localhost:{}:{remote}:{}",
        forward.local_port, forward.remote_port
    ))
}

/// Re-checks a stored host as the API did: a row can't make ssh read an option.
fn check(host: &Host) -> Result<(), String> {
    hostname(&host.hostname)?;
    if let Some(name) = &host.user {
        user(name)?;
    }
    if host.port == 0 {
        return Err("A port is a number from 1 to 65535.".into());
    }
    host.options.iter().try_for_each(|(k, v)| option(k, v))
}

fn file(name: &str, content: String) -> ExecFile {
    ExecFile {
        name: name.into(),
        content,
    }
}

/// Options from a request, checked; the errors by key.
pub fn options(sent: &BTreeMap<String, String>) -> Vec<(String, String)> {
    sent.iter()
        .filter_map(|(k, v)| option(k, v).err().map(|e| (k.clone(), e)))
        .collect()
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests;
