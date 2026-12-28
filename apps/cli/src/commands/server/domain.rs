//! Core's domain for `ainkrad core install`: the one given, the one Core has, or one asked for on
//! the terminal, with a suggestion that works at once (this server's address under sslip.io).

use std::io::{BufRead, IsTerminal, Write};
use std::net::{IpAddr, ToSocketAddrs};

use ainkrad_runner::{Error, Result};

use super::files::{self, app_domain};
use super::system::{fail, run};

const MISSING: &str =
    "Which address is Core for? Add it: sudo ainkrad core install --domain core.example.com";

/// The domain asked for, else the one Core has, else asked on the terminal.
pub fn the_domain(asked: Option<&str>, env: Option<&str>) -> Result<String> {
    let known = env.and_then(app_domain);
    let Some(name) = asked.or(known.as_deref()) else {
        return ask();
    };
    let name = files::domain(name).map_err(Error::Cli)?;
    if let Some(warning) = public_ip().and_then(|ip| elsewhere(&name, ip)) {
        println!("{warning}");
    }
    Ok(name)
}

/// Asks for the domain, suggesting one, and says so when the name points elsewhere: Enter then keeps it.
fn ask() -> Result<String> {
    if !std::io::stdin().is_terminal() {
        return fail(MISSING);
    }
    let ip = public_ip();
    let mut suggested = ip.and_then(sslip);
    loop {
        match &suggested {
            Some(name) => print!("Core's domain [{name}]: "),
            None => print!("Core's domain, pointing to this server (like core.example.com): "),
        }
        std::io::stdout().flush().ok();
        let mut line = String::new();
        if std::io::stdin().lock().read_line(&mut line).unwrap_or(0) == 0 {
            return fail(MISSING);
        }
        let typed = match (line.trim(), &suggested) {
            ("", Some(name)) => return Ok(name.clone()),
            ("", None) => return fail(MISSING),
            (typed, _) => typed.to_owned(),
        };
        let name = match files::domain(&typed) {
            Ok(name) => name,
            Err(problem) => {
                println!("{problem}");
                continue;
            }
        };
        match ip.and_then(|ip| elsewhere(&name, ip)) {
            None => return Ok(name),
            Some(warning) => {
                println!("{warning} Press Enter to keep it, or type another.");
                suggested = Some(name);
            }
        }
    }
}

/// This server's public address, as the web sees it. None when that can't be told.
fn public_ip() -> Option<IpAddr> {
    let trace = run(
        "curl",
        &[
            "-fsS",
            "--max-time",
            "5",
            "https://ainkrad.io/cdn-cgi/trace",
        ],
    )
    .ok()?;
    trace
        .lines()
        .find_map(|l| l.strip_prefix("ip="))?
        .parse()
        .ok()
}

/// `1.2.3.4` as `1-2-3-4.sslip.io`, a name that points to it with no setup.
fn sslip(ip: IpAddr) -> Option<String> {
    match ip {
        IpAddr::V4(v4) => Some(format!("{}.sslip.io", v4.to_string().replace('.', "-"))),
        IpAddr::V6(_) => None,
    }
}

/// What to say when `name` doesn't point to `ip` (a proxy in front of it can be why).
fn elsewhere(name: &str, ip: IpAddr) -> Option<String> {
    let found: Vec<IpAddr> = (name, 443)
        .to_socket_addrs()
        .map(|a| a.map(|a| a.ip()).collect())
        .unwrap_or_default();
    if found.contains(&ip) {
        return None;
    }
    Some(match found.first() {
        Some(other) => format!("{name} points to {other}, not this server ({ip})."),
        None => format!("{name} doesn't point anywhere yet; this server is {ip}."),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_suggestion_is_the_address_under_sslip() {
        assert_eq!(
            sslip("139.185.56.70".parse().unwrap()).as_deref(),
            Some("139-185-56-70.sslip.io")
        );
        assert_eq!(sslip("::1".parse().unwrap()), None);
    }

    #[test]
    fn a_name_that_points_here_is_fine() {
        assert_eq!(elsewhere("localhost", "127.0.0.1".parse().unwrap()), None);
        assert!(
            elsewhere("localhost", "192.0.2.1".parse().unwrap())
                .is_some_and(|w| w.contains("not this server"))
        );
    }
}
