//! Hosts (M3): places you SSH into. Each write and its `host.*` event commit together. A host's
//! terminal is a Terminals terminal that runs `ssh` ([`ssh::command`]); whether a host is
//! reachable is asked of a machine on demand and kept in memory ([`Reach`]), never polled.

use std::collections::{BTreeMap, HashMap};
use std::sync::Mutex;
use std::time::Duration;

use ainkrad_protocol::api::{self, Forward, Reachability};
use ainkrad_protocol::ids::HostId;
use ainkrad_protocol::link::Down;
use laravel::container::singleton;
use laravel::db::{self, Json};
use laravel::model::{create, update};
use laravel::time::Timestamp;
use laravel::validation::InvalidInput;
use serde_json::json;

use crate::event_log;
use crate::http::errors::problem;
use crate::hub::{Hub, NoReply};
use crate::models::{AuthKind, Device, Host, Kind, Project, SshKey, Terminal};
use crate::terminals::{self, NewTerminal};

pub mod connections;
pub mod ssh;

/// A check is answered from memory for this long.
const CHECK_KEPT: Duration = Duration::from_secs(60);

/// A host as a request describes it, whole: a new one, or an edited one merged over its row.
pub struct Draft {
    pub name: String,
    pub group: Option<String>,
    pub user: Option<String>,
    pub hostname: String,
    pub port: u16,
    pub auth: AuthKind,
    pub key_id: Option<String>,
    pub jump_host_id: Option<String>,
    /// Its jump host by name: another host of the same import, or one already added.
    pub jump_host: Option<String>,
    pub forwards: Vec<Forward>,
    pub options: BTreeMap<String, String>,
    pub projects: Vec<String>,
    pub notes: Option<String>,
    pub os: Option<String>,
}

impl Draft {
    /// The host as it is now, to merge an edit over.
    pub async fn of(host: &Host) -> laravel::Result<Self> {
        Ok(Self {
            name: host.name.clone(),
            group: host.group_name.clone(),
            user: host.user.clone(),
            hostname: host.hostname.clone(),
            port: host.ssh_port(),
            auth: host.auth,
            key_id: host.key_id.clone(),
            jump_host_id: host.jump_host_id.clone(),
            jump_host: None,
            forwards: host.forwards.0.clone(),
            options: host.options.0.clone(),
            projects: projects_of(std::slice::from_ref(&host.id))
                .await?
                .remove(&host.id)
                .unwrap_or_default(),
            notes: host.notes.clone(),
            os: host.os.clone(),
        })
    }
}

/// Every host, by name.
pub async fn list() -> laravel::Result<Vec<api::Host>> {
    let hosts = Host::query().order_by(Host::name).get().await?;
    shown(&hosts).await
}

/// One host as the API shows it.
pub async fn show(host: &Host) -> laravel::Result<api::Host> {
    Ok(shown(std::slice::from_ref(host)).await?.remove(0))
}

async fn shown(hosts: &[Host]) -> laravel::Result<Vec<api::Host>> {
    let ids: Vec<String> = hosts.iter().map(|h| h.id.clone()).collect();
    let mut projects = projects_of(&ids).await?;
    let reach = laravel::resolve::<Reach>().await?;
    Ok(hosts
        .iter()
        .map(|host| {
            let (status, at) = reach.get(&host.id);
            host.to_api(projects.remove(&host.id).unwrap_or_default(), status, at)
        })
        .collect())
}

/// Each host's live projects (deleted ones left out).
async fn projects_of(hosts: &[String]) -> laravel::Result<HashMap<String, Vec<String>>> {
    let live = db::table("projects")
        .select(["id"])
        .filter(db::col("deleted_at").is_null());
    let rows = db::table("host_projects")
        .select(["host_id", "project_id"])
        .filter(db::col("host_id").is_in(hosts) & db::col("project_id").is_in(live))
        .order_by("project_id")
        .get::<(String, String)>()
        .await?;
    let mut by_host: HashMap<String, Vec<String>> = HashMap::new();
    for (host, project) in rows {
        by_host.entry(host).or_default().push(project);
    }
    Ok(by_host)
}

/// Checks what field rules can't: ssh values, unique names, and that what it names exists.
/// `at(i)` is the path prefix of draft `i`; `me` the host being edited.
pub async fn validate(
    drafts: &[Draft],
    at: impl Fn(usize) -> String,
    me: Option<&str>,
) -> laravel::Result<()> {
    let mut errors = InvalidInput::new();
    let others: Vec<(String, String)> = Host::query()
        .get()
        .await?
        .into_iter()
        .filter(|h| Some(h.id.as_str()) != me)
        .map(|h| (h.name, h.id))
        .collect();
    let named = |name: &str| others.iter().any(|(n, _)| n.eq_ignore_ascii_case(name));
    for (i, draft) in drafts.iter().enumerate() {
        let p = at(i);
        let mut fail = |field: &str, message: String| {
            errors.add(format!("{p}{field}"), message);
        };
        let twice = drafts[..i]
            .iter()
            .any(|d| d.name.eq_ignore_ascii_case(&draft.name));
        if named(&draft.name) || twice {
            fail("name", format!("Another host is called {}.", draft.name));
        }
        if let Err(why) = ssh::hostname(&draft.hostname) {
            fail("hostname", why.into());
        }
        if let Some(Err(why)) = draft.user.as_deref().map(ssh::user) {
            fail("user", why.into());
        }
        if draft.port == 0 {
            fail("port", "A port is 1 to 65535.".into());
        }
        for (key, why) in ssh::options(&draft.options) {
            fail(&format!("options.{key}"), why);
        }
        for (j, forward) in draft.forwards.iter().enumerate() {
            if let Err(why) = ssh::hostname(&forward.remote_host) {
                fail(&format!("forwards.{j}.remote_host"), why.into());
            }
        }
        match (&draft.auth, &draft.key_id) {
            (AuthKind::Key, None) => fail("auth.key_id", "Pick a key.".into()),
            (AuthKind::Key, Some(id))
                if !SshKey::query().filter(SshKey::id.eq(id)).exists().await? =>
            {
                fail("auth.key_id", "Pick a key that still exists.".into());
            }
            _ => {}
        }
        if let Some(id) = &draft.jump_host_id
            && (Some(id.as_str()) == me || !others.iter().any(|(_, o)| o == id))
        {
            fail("jump_host_id", "Pick another host to jump through.".into());
        }
        if let Some(name) = &draft.jump_host {
            let in_batch = drafts
                .iter()
                .any(|d| &d.name == name && d.name != draft.name);
            if !in_batch && !others.iter().any(|(n, _)| n == name) {
                fail("jump_host", format!("No host is called {name}."));
            }
        }
        let live = Project::query()
            .filter(Project::id.is_in(&draft.projects) & Project::deleted_at.is_null())
            .count()
            .await?;
        if live != draft.projects.len() as u64 {
            fail("projects", "Pick projects that still exist.".into());
        }
    }
    if errors.is_empty() {
        Ok(())
    } else {
        Err(errors.into())
    }
}

/// Adds checked hosts, in one transaction: `host.created` each, in order.
pub async fn create(drafts: Vec<Draft>) -> laravel::Result<Vec<api::Host>> {
    let hosts = db::transaction(async |_| {
        let mut made: Vec<Host> = Vec::new();
        for draft in &drafts {
            let host = create!(Host {
                id: String::from(HostId::generate()),
                name: draft.name.clone(),
                group_name: draft.group.clone(),
                user: draft.user.clone(),
                hostname: draft.hostname.clone(),
                port: i32::from(draft.port),
                auth: draft.auth,
                key_id: draft.key(),
                jump_host_id: draft.jump_host_id.clone(),
                forwards: Json(draft.forwards.clone()),
                options: Json(draft.options.clone()),
                notes: draft.notes.clone(),
                os: draft.os.clone(),
            })
            .await?;
            set_projects(&host.id, &draft.projects).await?;
            made.push(host);
        }
        for (draft, host) in drafts.iter().zip(made.iter_mut()) {
            if let Some(name) = &draft.jump_host {
                let jump = Host::query().filter(Host::name.eq(name)).first().await?;
                let jump_host_id = jump.map(|j| j.id);
                update!(host { jump_host_id }).await?;
            }
        }
        let shown = shown(&made).await?;
        for host in &shown {
            event_log::append("host.created", host.id.as_str(), host).await?;
        }
        Ok(shown)
    })
    .await?;
    Ok(hosts)
}

impl Draft {
    /// The key column: only a key login keeps one.
    fn key(&self) -> Option<String> {
        self.key_id.clone().filter(|_| self.auth == AuthKind::Key)
    }
}

/// Saves a checked draft over the host, and says `host.updated`.
pub async fn edit(host: &mut Host, draft: Draft) -> laravel::Result<api::Host> {
    db::transaction(async |_| {
        update!(host {
            name: draft.name.clone(),
            group_name: draft.group.clone(),
            user: draft.user.clone(),
            hostname: draft.hostname.clone(),
            port: i32::from(draft.port),
            auth: draft.auth,
            key_id: draft.key(),
            jump_host_id: draft.jump_host_id.clone(),
            forwards: Json(draft.forwards.clone()),
            options: Json(draft.options.clone()),
            notes: draft.notes.clone(),
            os: draft.os.clone()
        })
        .await?;
        set_projects(&host.id, &draft.projects).await?;
        announce(host).await
    })
    .await
}

async fn announce(host: &Host) -> laravel::Result<api::Host> {
    let shown = show(host).await?;
    event_log::append("host.updated", &host.id, &shown).await?;
    Ok(shown)
}

async fn set_projects(host: &str, projects: &[String]) -> laravel::Result<()> {
    db::table("host_projects")
        .filter(db::col("host_id").eq(host))
        .delete()
        .await?;
    let rows: Vec<_> = (projects.iter())
        .map(|project| db::values! { host_id: host, project_id: project })
        .collect();
    if !rows.is_empty() {
        db::table("host_projects").insert(rows).await?;
    }
    Ok(())
}

/// Deletes a host no other host jumps through, and says `host.deleted`.
pub async fn delete(host: Host) -> laravel::Result<()> {
    let through: Vec<String> = Host::query()
        .filter(Host::jump_host_id.eq(&host.id))
        .pluck(Host::name)
        .await?;
    if !through.is_empty() {
        return Err(problem(
            409,
            format!(
                "{} jumps through this host: change that first.",
                through.join(", ")
            ),
        ));
    }
    laravel::resolve::<Reach>().await?.forget(&host.id);
    db::transaction(async |_| {
        let id = host.id.clone();
        host.delete().await?;
        event_log::append("host.deleted", &id, json!({ "id": id })).await?;
        Ok(())
    })
    .await
}

/// Opens a terminal running `ssh` to the host on a machine, and says `host.updated`.
pub async fn connect(
    host: &mut Host,
    runner_id: String,
    cols: u16,
    rows: u16,
) -> laravel::Result<Terminal> {
    let key = key_of(host).await?;
    let jump = match &host.jump_host_id {
        Some(id) => Host::find(id.as_str()).await?,
        None => None,
    };
    let jump_key = match &jump {
        Some(jump) => key_of(jump).await?,
        None => None,
    };
    let shown = show(host).await?;
    let jumps = match &jump {
        Some(jump) => Some(show(jump).await?),
        None => None,
    };
    let target = ssh::Login {
        host: &shown,
        key: key.as_deref(),
    };
    let through = jumps.as_ref().map(|host| ssh::Login {
        host,
        key: jump_key.as_deref(),
    });
    let exec = ssh::command(&target, through.as_ref()).map_err(|why| problem(409, why))?;
    let terminal = terminals::create(NewTerminal {
        runner_id,
        folder: api::TerminalFolder::Home,
        cols,
        rows,
        title: Some(host.name.clone()),
        exec: Some(exec),
        host_id: Some(host.id.clone()),
    })
    .await?;
    db::transaction(async |_| {
        update!(host {
            last_connected_at: Some(laravel::now().timestamp())
        })
        .await?;
        announce(host).await
    })
    .await?;
    Ok(terminal)
}

/// The host's private key, for a key login.
async fn key_of(host: &Host) -> laravel::Result<Option<String>> {
    let Some(id) = host
        .key_id
        .as_deref()
        .filter(|_| host.auth == AuthKind::Key)
    else {
        return Ok(None);
    };
    match SshKey::find(id).await {
        Ok(key) => Ok(key.map(|k| k.private_key.to_string())),
        Err(error) => {
            tracing::warn!(id, %error, "couldn't read a key; was APP_KEY changed?");
            Err(problem(
                409,
                "Core can't read this host's key: import it again.",
            ))
        }
    }
}

/// Whether `runner` (else the first machine online) reaches the host's port, asked at most
/// once a minute per host.
pub async fn check(host: &Host, runner: Option<String>) -> laravel::Result<api::Host> {
    let reach = laravel::resolve::<Reach>().await?;
    if reach.fresh(&host.id) {
        return show(host).await;
    }
    let hub = laravel::resolve::<Hub>().await?;
    let runner = match runner {
        Some(runner) => runner,
        None => Device::query()
            .filter(Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null())
            .order_by(Device::id)
            .pluck(Device::id)
            .await?
            .into_iter()
            .find(|id| hub.online(id))
            .ok_or_else(|| problem(503, "No machine is online to check from."))?,
    };
    let (hostname, port) = (host.hostname.clone(), host.ssh_port());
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
    let reachable = reply.data.is_some_and(|d| d["reachable"] == true);
    reach.set(&host.id, reachable);
    show(host).await
}

/// The last check of each host, in memory: Core restarting forgets them (`unknown`).
pub struct Reach {
    checks: Mutex<HashMap<String, (bool, Timestamp)>>,
}

#[singleton]
async fn reach() -> laravel::Result<Reach> {
    Ok(Reach {
        checks: Mutex::new(HashMap::new()),
    })
}

impl Reach {
    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, (bool, Timestamp)>> {
        self.checks
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    fn get(&self, host: &str) -> (Reachability, Option<Timestamp>) {
        match self.lock().get(host) {
            Some(&(true, at)) => (Reachability::Reachable, Some(at)),
            Some(&(false, at)) => (Reachability::Offline, Some(at)),
            None => (Reachability::Unknown, None),
        }
    }

    fn fresh(&self, host: &str) -> bool {
        let kept = laravel::time::SignedDuration::try_from(CHECK_KEPT).unwrap_or_default();
        self.lock()
            .get(host)
            .is_some_and(|&(_, at)| laravel::now().timestamp().duration_since(at) < kept)
    }

    fn set(&self, host: &str, reachable: bool) {
        self.lock()
            .insert(host.to_owned(), (reachable, laravel::now().timestamp()));
    }

    fn forget(&self, host: &str) {
        self.lock().remove(host);
    }
}
