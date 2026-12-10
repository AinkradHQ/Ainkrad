//! Bonjour: while it serves, Core announces itself on the local network as `_ainkrad._tcp`, so the apps list it in
//! Setup. The TXT record carries what an app needs: the address to use (`url`) and the API version (`api`). Turn it off
//! with `CORE_DISCOVERABLE=false`.

use std::collections::HashMap;
use std::sync::OnceLock;

use mdns_sd::{ServiceDaemon, ServiceInfo};

use crate::config::core::Core;
use crate::pairing;

/// The service type the apps browse for.
pub const SERVICE_TYPE: &str = "_ainkrad._tcp.local.";

/// The responder and the announced name, kept while Core serves; `withdraw` takes the announcement back.
static DAEMON: OnceLock<(ServiceDaemon, String)> = OnceLock::new();

/// Announces this Core, once. `main` hooks it in only when the run serves, so a console command (`pair`, `migrate`)
/// never announces. Discovery is a convenience: a failure is logged, never fatal.
pub fn announce() {
    let config = laravel::config();
    let core = config.section::<Core>();
    if !core.discoverable || DAEMON.get().is_some() {
        return;
    }
    let url = pairing::core_url();
    if is_loopback(&url) {
        // Another computer would read this address as itself.
        tracing::warn!(%url, "Core isn't announced on the local network: APP_URL is this computer's own address");
        return;
    }
    match responder(&core.name, &url, config.server.port) {
        Ok(announced) => {
            if let Err((daemon, _)) = DAEMON.set(announced) {
                let _ = daemon.shutdown();
            }
        }
        Err(error) => tracing::warn!(%error, "Core isn't announced on the local network"),
    }
}

/// Core stopped: says goodbye on the network, so apps drop it at once instead of when their cache expires.
pub fn withdraw() {
    let Some((daemon, fullname)) = DAEMON.get() else {
        return;
    };
    if let Ok(done) = daemon.unregister(fullname) {
        let _ = done.recv_timeout(std::time::Duration::from_secs(1));
    }
    let _ = daemon.shutdown();
}

/// `url`'s host is this computer only (`localhost`, `127.x`, `::1`).
fn is_loopback(url: &str) -> bool {
    let rest = url.split_once("://").map_or(url, |(_, rest)| rest);
    let host = if let Some(bracketed) = rest.strip_prefix('[') {
        bracketed.split(']').next().unwrap_or_default()
    } else {
        rest.split([':', '/']).next().unwrap_or_default()
    };
    host.eq_ignore_ascii_case("localhost")
        || host
            .parse::<std::net::IpAddr>()
            .is_ok_and(|ip| ip.is_loopback())
}

fn responder(name: &str, url: &str, port: u16) -> Result<(ServiceDaemon, String), mdns_sd::Error> {
    let daemon = ServiceDaemon::new()?;
    let properties = HashMap::from([
        ("url".to_owned(), url.to_owned()),
        ("api".to_owned(), ainkrad_protocol::API.to_string()),
    ]);
    let service = ServiceInfo::new(SERVICE_TYPE, name, &host_name(name), "", port, properties)?
        .enable_addr_auto();
    let fullname = service.get_fullname().to_owned();
    daemon.register(service)?;
    Ok((daemon, fullname))
}

/// A `.local.` host name for the record: the Core's name in letters, digits and dashes (`core` when none are left).
/// Apps connect with the TXT record's `url`, so it only has to be valid.
// ponytail: two Cores with the same name on one network share a host name; derive it from the machine's own host
// name if that ever happens.
fn host_name(name: &str) -> String {
    let slug: String = name
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() {
                c.to_ascii_lowercase()
            } else {
                '-'
            }
        })
        .collect();
    let slug = slug.trim_matches('-');
    format!(
        "{}-ainkrad-core.local.",
        if slug.is_empty() { "core" } else { slug }
    )
}

#[cfg(test)]
mod tests {
    use super::{host_name, is_loopback};

    #[test]
    fn the_host_name_is_dns_safe() {
        assert_eq!(host_name("Home Core!"), "home-core-ainkrad-core.local.");
        assert_eq!(host_name("Ainkrad"), "ainkrad-ainkrad-core.local.");
        assert_eq!(host_name("ホーム"), "core-ainkrad-core.local.");
    }

    #[test]
    fn a_loopback_address_is_never_announced() {
        for url in [
            "http://127.0.0.1:7420",
            "http://localhost:7420",
            "http://[::1]:7420",
            "https://LOCALHOST",
        ] {
            assert!(is_loopback(url), "{url}");
        }
        for url in [
            "https://home-core.local:7420",
            "http://192.168.1.20:7420",
            "https://[fe80::1]",
        ] {
            assert!(!is_loopback(url), "{url}");
        }
    }
}
