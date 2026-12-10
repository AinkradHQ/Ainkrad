//! Bonjour: while it serves, Core announces itself on the local network as `_ainkrad._tcp`, so the apps list it in
//! Setup. The TXT record carries what an app needs: the address to use (`url`) and the API version (`api`). Turn it off
//! with `CORE_DISCOVERABLE=false`.

use std::collections::HashMap;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, Ordering};

use mdns_sd::{ServiceDaemon, ServiceInfo};

use crate::config::core::Core;
use crate::pairing;

/// The service type the apps browse for.
pub const SERVICE_TYPE: &str = "_ainkrad._tcp.local.";

static SERVING: AtomicBool = AtomicBool::new(false);
/// The responder and the announced name, kept while Core serves; `withdraw` takes the announcement back.
static DAEMON: OnceLock<(ServiceDaemon, String)> = OnceLock::new();

/// `main` calls this when the run serves, so a console command (`pair`, `migrate`) never announces.
pub fn serving() {
    SERVING.store(true, Ordering::Relaxed);
}

/// Announces this Core, once, when it serves. Discovery is a convenience: a failure is logged, never fatal.
pub fn announce() {
    let core = laravel::config().section::<Core>().clone();
    if !SERVING.load(Ordering::Relaxed) || !core.discoverable || DAEMON.get().is_some() {
        return;
    }
    let port = laravel::config().server.port;
    match responder(&core.name, port) {
        Ok(announced) => {
            let _ = DAEMON.set(announced);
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

fn responder(name: &str, port: u16) -> Result<(ServiceDaemon, String), mdns_sd::Error> {
    let daemon = ServiceDaemon::new()?;
    let properties = HashMap::from([
        ("url".to_owned(), pairing::core_url()),
        ("api".to_owned(), ainkrad_protocol::API.to_string()),
    ]);
    let service = ServiceInfo::new(SERVICE_TYPE, name, &host_name(name), "", port, properties)?
        .enable_addr_auto();
    let fullname = service.get_fullname().to_owned();
    daemon.register(service)?;
    Ok((daemon, fullname))
}

/// A `.local.` host name for the record: the Core's name in letters, digits and dashes. Apps connect with the TXT
/// record's `url`, so it only has to be valid and unique enough.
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
    format!("{}-ainkrad-core.local.", slug.trim_matches('-'))
}

#[cfg(test)]
mod tests {
    use super::host_name;

    #[test]
    fn the_host_name_is_dns_safe() {
        assert_eq!(host_name("Home Core!"), "home-core-ainkrad-core.local.");
        assert_eq!(host_name("Ainkrad"), "ainkrad-ainkrad-core.local.");
    }
}
