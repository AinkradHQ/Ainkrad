//! Whether a host is reachable: asked of a machine on demand (a TCP dial), never polled, and
//! kept in memory per host and machine, since each machine sees its own network.
//!
//! A host behind jump hosts can't be dialled: only its last jump host reaches it, and getting
//! there means logging in to each hop. So its outermost jump host is dialled instead, and the
//! host reads `behind_jump` when that answers (`offline` when it doesn't).

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::Duration;

use ainkrad_protocol::api::{self, Reachability};
use ainkrad_protocol::link::Down;
use laravel::container::singleton;
use laravel::time::Timestamp;

use crate::http::errors::problem;
use crate::hub::{Hub, NoReply};
use crate::models::{Device, Host, Kind};

/// A check is answered from memory for this long.
const KEPT: Duration = Duration::from_secs(60);

/// Whether `runner` (else the first machine online) reaches the host, asked at most once a
/// minute per host and machine.
pub async fn check(host: &Host, runner: Option<String>) -> laravel::Result<api::Host> {
    let hub = laravel::resolve::<Hub>().await?;
    let runner = machine(&hub, runner).await?;
    let reach = laravel::resolve::<Reach>().await?;
    if reach.fresh(&host.id, &runner) {
        return super::show(host).await;
    }
    let jumps = super::jumps_of(host).await?;
    let dialled = jumps.last().unwrap_or(host);
    let (hostname, port) = (dialled.hostname.clone(), dialled.ssh_port());
    let reply = hub
        .request(&runner, |req| Down::HostCheck {
            req,
            host: hostname,
            port,
        })
        .await
        .map_err(|no| match no {
            NoReply::Offline => problem(503, "That machine isn't connected."),
            NoReply::Timeout => problem(504, "The machine didn't answer in time. Try again."),
        })?;
    let status = match (
        reply.data.is_some_and(|d| d["reachable"] == true),
        jumps.is_empty(),
    ) {
        (false, _) => Reachability::Offline,
        (true, true) => Reachability::Reachable,
        (true, false) => Reachability::BehindJump,
    };
    reach.set(&host.id, &runner, status);
    super::show(host).await
}

/// `runner`, else the first machine online.
pub(super) async fn machine(hub: &Hub, runner: Option<String>) -> laravel::Result<String> {
    match runner {
        Some(runner) => Ok(runner),
        None => Device::query()
            .filter(Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null())
            .order_by(Device::id)
            .pluck(Device::id)
            .await?
            .into_iter()
            .find(|id| hub.online(id))
            .ok_or_else(|| problem(503, "No machine is online to ask.")),
    }
}

/// The last check of each host from each machine: Core restarting forgets them (`unknown`).
pub struct Reach {
    checks: Mutex<HashMap<(String, String), (Reachability, Timestamp)>>,
}

#[singleton]
async fn reach() -> laravel::Result<Reach> {
    Ok(Reach {
        checks: Mutex::new(HashMap::new()),
    })
}

type Checks = HashMap<(String, String), (Reachability, Timestamp)>;

impl Reach {
    fn lock(&self) -> std::sync::MutexGuard<'_, Checks> {
        self.checks
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// The newest answer about `host`, from any machine.
    pub fn get(&self, host: &str) -> (Reachability, Option<Timestamp>) {
        let checks = self.lock();
        let newest = (checks.iter())
            .filter(|((h, _), _)| h == host)
            .max_by_key(|(_, (_, at))| *at);
        match newest {
            Some((_, (status, at))) => (status.clone(), Some(*at)),
            None => (Reachability::Unknown, None),
        }
    }

    fn fresh(&self, host: &str, runner: &str) -> bool {
        let kept = laravel::time::SignedDuration::try_from(KEPT).unwrap_or_default();
        self.lock()
            .get(&(host.to_owned(), runner.to_owned()))
            .is_some_and(|&(_, at)| laravel::now().timestamp().duration_since(at) < kept)
    }

    fn set(&self, host: &str, runner: &str, status: Reachability) {
        let at = laravel::now().timestamp();
        self.lock()
            .insert((host.to_owned(), runner.to_owned()), (status, at));
    }

    pub fn forget(&self, host: &str) {
        self.lock().retain(|(h, _), _| h != host);
    }
}
