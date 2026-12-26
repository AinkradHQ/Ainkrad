//! Hosts (M3): places you SSH into. Each write and its `host.*` event commit together. A host's
//! terminal is a Terminals terminal that runs `ssh` ([`ssh::command`]); whether a host is
//! reachable is asked of a machine on demand ([`reach`]), never polled.

use std::collections::{BTreeMap, HashMap};

use ainkrad_protocol::api::{self, Forward, MAX_JUMPS};
use ainkrad_protocol::ids::HostId;
use ainkrad_protocol::link::term;
use laravel::db::{self, Json};
use laravel::model::{create, update};
use serde_json::json;

use crate::event_log;
use crate::http::errors::problem;
use crate::models::{AuthKind, Host, SshKey, Terminal};
use crate::terminals::{self, NewTerminal};

pub mod connections;
pub mod keys;
pub mod passwords;
pub mod reach;
mod rules;
pub mod ssh;

use reach::Reach;
pub use reach::check;
pub use rules::validate;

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
    /// `None` keeps the stored password, `Some(None)` clears it, `Some(Some(p))` stores `p`.
    pub password: Option<Option<String>>,
}

impl Draft {
    /// Names as a person meant them: without spaces around.
    #[must_use]
    pub fn tidy(mut self) -> Self {
        self.name = self.name.trim().to_owned();
        self.group = self
            .group
            .map(|g| g.trim().to_owned())
            .filter(|g| !g.is_empty());
        self.jump_host = self.jump_host.map(|j| j.trim().to_owned());
        self
    }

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
            password: None,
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
    let with_password = passwords::stored(&ids).await?;
    let reach = laravel::resolve::<Reach>().await?;
    Ok(hosts
        .iter()
        .map(|host| {
            let (status, at) = reach.get(&host.id);
            let projects = projects.remove(&host.id).unwrap_or_default();
            host.to_api(projects, status, at, with_password.contains(&host.id))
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

/// The host's jump hosts, nearest first: its own, that one's, and so on.
pub async fn jumps_of(host: &Host) -> laravel::Result<Vec<Host>> {
    let mut jumps: Vec<Host> = Vec::new();
    let mut next = host.jump_host_id.clone();
    while let Some(id) = next {
        if jumps.len() == MAX_JUMPS || id == host.id || jumps.iter().any(|j| j.id == id) {
            return Err(problem(
                409,
                "This host's jump hosts loop or go past 3: edit them.",
            ));
        }
        let Some(jump) = Host::find(id.as_str()).await? else {
            break;
        };
        next = jump.jump_host_id.clone();
        jumps.push(jump);
    }
    Ok(jumps)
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
            passwords::save(&host.id, draft.auth, draft.password.clone()).await?;
            made.push(host);
        }
        let everyone = Host::query().get().await?;
        for (draft, host) in drafts.iter().zip(made.iter_mut()) {
            if let Some(name) = &draft.jump_host {
                let jump_host_id = (everyone.iter())
                    .find(|j| j.name.eq_ignore_ascii_case(name))
                    .map(|j| j.id.clone());
                update!(host { jump_host_id }).await?;
            }
        }
        let shown = shown(&made).await?;
        for host in &shown {
            event_log::append("host.created", host.id.as_str(), host).await?;
        }
        Ok(shown)
    })
    .await
    .map_err(raced)?;
    Ok(hosts)
}

/// A key or jump host deleted, or a name taken, between the checks and the save: worded, not
/// a database error.
fn raced(error: laravel::Error) -> laravel::Error {
    if db::is_foreign_key_violation(&error) {
        problem(
            409,
            "Its key or jump host was deleted just now: pick again.",
        )
    } else if db::is_unique_violation(&error) {
        problem(409, "Another host took that name just now: pick another.")
    } else {
        error
    }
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
        passwords::save(&host.id, draft.auth, draft.password.clone()).await?;
        announce(host).await
    })
    .await
    .map_err(raced)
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

/// Deletes a host no other host jumps through, and says `host.deleted`. The rule is checked
/// under the host's row lock, so an edit pointing at it waits and then fails.
pub async fn delete(host: Host) -> laravel::Result<()> {
    let id = host.id.clone();
    db::transaction(async |_| {
        Host::query()
            .filter(Host::id.eq(&id))
            .lock_for_update()
            .first()
            .await?;
        let through: Vec<String> = Host::query()
            .filter(Host::jump_host_id.eq(&id))
            .pluck(Host::name)
            .await?;
        if !through.is_empty() {
            let verb = if through.len() == 1 { "jumps" } else { "jump" };
            let who = through.join(", ");
            return Err(problem(
                409,
                format!("{who} {verb} through this host: change that first."),
            ));
        }
        host.delete().await?;
        event_log::append("host.deleted", &id, json!({ "id": id })).await?;
        Ok(())
    })
    .await?;
    laravel::resolve::<Reach>().await?.forget(&id);
    Ok(())
}

/// Opens a terminal running `ssh` to the host, through its jump hosts, on a machine.
pub async fn connect(
    host: &Host,
    runner_id: String,
    cols: u16,
    rows: u16,
) -> laravel::Result<Terminal> {
    let jumps = jumps_of(host).await?;
    let mut hops = Vec::new();
    for hop in std::iter::once(host).chain(&jumps) {
        hops.push((show(hop).await?, key_of(hop).await?));
    }
    // A stored password goes only to a host reached straight: every ssh started under this
    // terminal shares its askpass, so a jump hop's would be offered it too. Validation refuses a
    // password with a jump host, and `ssh::command` turns off the user's own config's proxies.
    let password = match jumps.is_empty() {
        true => passwords::for_connect(host).await?,
        false => None,
    };
    let [(target, key), jump_hops @ ..] = hops.as_slice() else {
        return Err(problem(500, "No host to connect to."));
    };
    let target = ssh::Login {
        host: target,
        key: key.as_deref(),
        password: password.as_deref(),
    };
    let through: Vec<ssh::Login<'_>> = (jump_hops.iter())
        .map(|(host, key)| ssh::Login {
            host,
            key: key.as_deref(),
            password: None,
        })
        .collect();
    let exec = ssh::command(&target, &through).map_err(|why| problem(409, why))?;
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
    Ok(terminal)
}

/// A host's terminal logged in (ssh took it over): the host was connected to now. A connect
/// left at a prompt, or refused, never gets here.
pub async fn logged_in(runner: &str, connected: term::Connected) -> laravel::Result<()> {
    let terminal = Terminal::query()
        .filter(Terminal::id.eq(connected.term_id.as_str()) & Terminal::runner_id.eq(runner))
        .first()
        .await?;
    let Some(id) = terminal.and_then(|t| t.host_id) else {
        return Ok(());
    };
    let Some(mut host) = Host::find(id.as_str()).await? else {
        return Ok(());
    };
    db::transaction(async |_| {
        update!(host {
            last_connected_at: Some(laravel::now().timestamp())
        })
        .await?;
        announce(&host).await
    })
    .await?;
    Ok(())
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
