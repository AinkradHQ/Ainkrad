//! A host's SSH keys before a first connect (the fingerprint card): the machine that connects
//! scans them, the person compares them, and only the keys they saw are trusted (`host.keys`).

use ainkrad_protocol::link::{Down, HostKeysReply};

use crate::http::errors::problem;
use crate::hub::{Hub, NoReply};
use crate::models::Host;

/// `{known}`, or `{known: false, keys}`; with `trust`, `{known: true}` once they are added.
pub async fn keys(
    host: &Host,
    runner: Option<String>,
    trust: Vec<String>,
) -> laravel::Result<HostKeysReply> {
    // Behind jump hosts the machine can't scan it: ssh asks on the way, as before.
    if !super::jumps_of(host).await?.is_empty() {
        return Ok(HostKeysReply {
            known: true,
            keys: Vec::new(),
        });
    }
    let hub = laravel::resolve::<Hub>().await?;
    let runner = super::reach::machine(&hub, runner).await?;
    let (hostname, port) = (host.hostname.clone(), host.ssh_port());
    let reply = hub
        .request(&runner, |req| Down::HostKeys {
            req,
            host: hostname,
            port,
            trust,
        })
        .await
        .map_err(|no| match no {
            NoReply::Offline => problem(503, "That machine isn't connected."),
            NoReply::Timeout => problem(504, "The machine didn't answer in time. Try again."),
        })?;
    if !reply.ok {
        return Err(problem(
            422,
            reply
                .error
                .unwrap_or_else(|| "The host's keys couldn't be read.".to_owned()),
        ));
    }
    serde_json::from_value(reply.data.unwrap_or_default())
        .map_err(|_| problem(502, "The machine's answer couldn't be read."))
}
