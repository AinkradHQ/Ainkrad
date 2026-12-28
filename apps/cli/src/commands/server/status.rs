//! `ainkrad core status`: whether Core runs, and which build it is.

use ainkrad_protocol::api::Health;
use ainkrad_runner::Result;
use ainkrad_runner::join::Core;
use serde_json::json;

use super::files::{SITE, UNIT, local as local_url};
use super::system::{active, fail, read, works};
use super::{installed, shown};
use crate::cli::build as this_build;
use crate::connection::Connection;
use crate::output::show;

/// `ainkrad core status`: on Core's server, the service and which build runs; elsewhere, the Core
/// this computer is connected to.
pub fn status(json: bool) -> Result<()> {
    let here = installed();
    let (url, health) = if here {
        (local_url(), local())
    } else {
        let url = Connection::load()?.core_url;
        let health = Core::new(&url).call("GET", "/api/health", None, None::<&()>);
        (url, health)
    };
    let address = here.then(domain).flatten();
    let address = address.map(|domain| format!("https://{domain}"));
    let service = here.then(|| {
        match (
            active(UNIT),
            works("systemctl", &["is-enabled", "--quiet", UNIT]),
        ) {
            (true, true) => "running, starts at boot",
            (true, false) => "running, but won't start at boot: sudo systemctl enable ainkrad-core",
            (false, _) => "stopped: sudo systemctl start ainkrad-core",
        }
    });
    let value = json!({ "service": service, "address": address, "core": health.as_ref().ok() });
    show(json, &value, |_| {
        let mut lines = Vec::new();
        lines.extend(service.map(|service| format!("Service  {service}")));
        lines.push(match &health {
            Ok(health) => format!("Core     {} {}", health.name, shown(health)),
            Err(error) => format!("Core     doesn't answer. {error}"),
        });
        lines.push(format!("Address  {}", address.as_deref().unwrap_or(&url)));
        lines.extend(health.as_ref().ok().and_then(other_build));
        lines
    });
    match health {
        Ok(_) => Ok(()),
        Err(_) => fail("Core isn't running."),
    }
}

/// A line that says Core and this `ainkrad` are different builds, so a stale one is plain.
pub fn other_build(health: &Health) -> Option<String> {
    let (core, this) = (shown(health), this_build());
    (health.commit.is_some() && core != this).then(|| {
        format!("Note     this ainkrad is another build: {this}. One of the two is older.")
    })
}

/// The domain Caddy serves Core at, from Core's site: readable without root, unlike `.env`, so a
/// plain `ainkrad core status` works.
fn domain() -> Option<String> {
    let site = read(SITE).ok()??;
    let line = site.lines().find(|line| line.ends_with(" {"))?;
    Some(line.trim_end_matches(" {").to_owned())
}

/// Core's health on this server, past Caddy. Core answers only for its own address, so the
/// request names it.
pub fn local() -> Result<Health> {
    let domain = domain().unwrap_or_default();
    let host = [("host", domain.as_str())];
    let (status, text) =
        Core::new(&local_url()).send("GET", "/api/health", None, &host, None::<&()>)?;
    serde_json::from_str(&text).or_else(|_| fail(format!("It answered {status}: {text}")))
}
