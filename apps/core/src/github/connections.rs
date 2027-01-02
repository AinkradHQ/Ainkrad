//! GitHub connections (M2 E3-7 C7): each a GitHub account Core holds a token for, a `github` row
//! in `logins`, tried in priority order. Its meta keeps what isn't secret: the owners it reaches
//! (the account and its organizations), its repo count and its scopes. Each repo uses the first
//! usable connection that reaches its owner.

use ainkrad_protocol::api::GitHubConnection;
use ainkrad_protocol::ids::LoginId;
use ainkrad_protocol::link::{GitHub as StartGitHub, GitIdentity};
use laravel::db;
use laravel::http::client;
use laravel::model::{create, update};
use serde_json::{Value, json};

use super::{API, NAME};
use crate::event_log;
use crate::http::errors::problem;
use crate::logins;
use crate::models::{AccountState, Login, Secret, Session};

/// Every connection, first to last. With `refresh`, each usable one asks GitHub again for its
/// owners and repo count.
pub async fn list(refresh: bool) -> laravel::Result<Vec<GitHubConnection>> {
    let mut shown = Vec::new();
    for mut row in rows().await? {
        if refresh
            && row.state == AccountState::Ready
            && let Some(token) = token_of(&row)
        {
            match describe(&token, scopes(&row)).await {
                Ok(Some((login, meta))) => {
                    update!(row {
                        label: login,
                        meta: Some(meta)
                    })
                    .await?;
                }
                // GitHub refused the token: say so rather than show it as ready.
                Ok(None) => {
                    expire(&token).await?;
                    row.state = AccountState::Expired;
                }
                Err(error) => {
                    tracing::warn!(id = %row.id, %error, "couldn't refresh a GitHub connection");
                }
            }
        }
        shown.push(to_api(&row));
    }
    Ok(shown)
}

/// Saves `token` (from the device login, or pasted) as its account's connection: an account
/// already connected gets it and keeps its place, a new one goes last. None when GitHub refuses it.
pub(crate) async fn save(
    token: String,
    scopes: Vec<String>,
    device: String,
) -> laravel::Result<Option<GitHubConnection>> {
    let Some((login, meta)) = describe(&token, scopes).await? else {
        return Ok(None);
    };
    let secret = Secret {
        agent: NAME.to_owned(),
        env: [("GH_TOKEN".to_owned(), token)].into(),
        files: Default::default(),
    };
    let row = db::transaction(async |_| {
        let order = logins::locked_order(NAME).await?;
        // Found without decrypting it, so one whose token no longer decrypts is replaced too.
        let known: Option<Place> = db::table("logins")
            .filter(db::col("agent").eq(NAME) & db::col("label").eq(login.as_str()))
            .get::<Place>()
            .await?
            .into_iter()
            .next();
        let place = match known {
            Some(known) => {
                db::table("logins")
                    .filter(db::col("id").eq(known.id.as_str()))
                    .delete()
                    .await?;
                known
            }
            None => Place {
                id: String::from(LoginId::generate()),
                priority: i32::try_from(order.len() + 1).unwrap_or(i32::MAX),
                version: 0,
            },
        };
        let row = create!(Login {
            id: place.id,
            agent: NAME.to_owned(),
            label: login.clone(),
            priority: place.priority,
            state: AccountState::Ready,
            limited_until: None,
            kind: "oauth".to_owned(),
            value: secret.clone(),
            version: place.version + 1,
            updated_by: device.clone(),
            meta: Some(meta.clone()),
        })
        .await?;
        event_log::append("github.logged_in", &row.id, to_api(&row)).await?;
        Ok(row)
    })
    .await?;
    tracing::info!(id = %row.id, login = %row.label, "connected a GitHub account");
    Ok(Some(to_api(&row)))
}

/// Where a connection stands, read without decrypting it.
#[derive(db::FromRow)]
struct Place {
    id: String,
    priority: i32,
    version: i64,
}

/// Moves a connection to `priority` (1 first; past the end is last).
pub async fn move_to(id: &str, priority: u32) -> laravel::Result<GitHubConnection> {
    db::transaction(async |_| {
        connection(id).await?;
        logins::place(NAME, id, priority).await?;
        let row = connection(id).await?;
        event_log::append("github.updated", &row.id, to_api(&row)).await?;
        Ok(to_api(&row))
    })
    .await
}

/// Removes a connection and its token. Never loads the row, so one that no longer decrypts can
/// still go.
pub async fn delete(id: &str) -> laravel::Result<()> {
    db::transaction(async |_| {
        logins::lock(NAME).await?;
        let deleted = db::table("logins")
            .filter(db::col("id").eq(id) & db::col("agent").eq(NAME))
            .delete()
            .await?;
        if deleted == 0 {
            return Err(problem(404, "No such GitHub connection."));
        }
        logins::renumber(&logins::locked_order(NAME).await?).await?;
        event_log::append("github.deleted", id, json!({ "id": id })).await?;
        Ok(())
    })
    .await
}

/// The token of the first usable connection that reaches `owner`; any usable one when none does
/// (a repo shared with the account), or for no owner.
pub(crate) async fn token_for(owner: Option<&str>) -> Option<String> {
    let usable: Vec<Login> = (rows().await.ok()?.into_iter())
        .filter(|row| row.state == AccountState::Ready && token_of(row).is_some())
        .collect();
    let reaches = |row: &&Login| {
        owner.is_some_and(|owner| owners(row).iter().any(|o| o.eq_ignore_ascii_case(owner)))
    };
    let row = usable.iter().find(reaches).or(usable.first())?;
    token_of(row)
}

/// Every usable connection's token, first to last.
pub(crate) async fn tokens() -> Vec<String> {
    let rows = rows().await.unwrap_or_default();
    (rows.iter())
        .filter(|row| row.state == AccountState::Ready)
        .filter_map(token_of)
        .collect()
}

/// Marks the connection holding `token` expired: GitHub refused it. Returns its id.
pub(crate) async fn expire(token: &str) -> laravel::Result<Option<String>> {
    for mut row in rows().await? {
        if token_of(&row).as_deref() == Some(token) {
            update!(row {
                state: AccountState::Expired
            })
            .await?;
            event_log::append("github.updated", &row.id, to_api(&row)).await?;
            return Ok(Some(row.id));
        }
    }
    Ok(None)
}

/// The id of the connection holding `token`, to tell one person's answers from another's.
pub(crate) async fn id_of(token: &str) -> laravel::Result<Option<String>> {
    Ok((rows().await?.into_iter())
        .find(|row| token_of(row).as_deref() == Some(token))
        .map(|row| row.id))
}

/// The token for a `session.start` on a repo of `owner`, if a connection has one.
pub async fn for_start(owner: Option<&str>) -> laravel::Result<Option<StartGitHub>> {
    let wanted: Vec<String> = owner.map(str::to_owned).into_iter().collect();
    for_owners(&wanted).await
}

/// The tokens for a job on repos of `wanted` (first owner first): the first owner's token, and
/// each owner's own, so repos of different owners each get one that reaches them. The commit
/// `identity` is always the first owner's account (or the first usable one), whichever owner a
/// repo belongs to.
pub async fn for_owners(wanted: &[String]) -> laravel::Result<Option<StartGitHub>> {
    let usable: Vec<Login> = (rows().await?.into_iter())
        .filter(|row| row.state == AccountState::Ready && token_of(row).is_some())
        .collect();
    let reaching_row = |owner: &str| {
        (usable.iter()).find(|row| owners(row).iter().any(|o| o.eq_ignore_ascii_case(owner)))
    };
    let first = wanted.first().and_then(|owner| reaching_row(owner));
    let Some(row) = first.or_else(|| usable.first()) else {
        return Ok(None);
    };
    let Some(token) = token_of(row) else {
        return Ok(None);
    };
    let owners = (wanted.iter())
        .filter_map(|owner| {
            let token = reaching_row(owner).and_then(token_of)?;
            Some((owner.to_lowercase(), token))
        })
        .collect();
    Ok(Some(StartGitHub {
        token,
        owners,
        identity: Some(identity(row)),
        expires_at: None,
    }))
}

/// The tokens for `runner`'s daily clean: only for the owners of repos its sessions worked on,
/// the only checkouts it cleans.
pub async fn for_clean(runner: &str) -> laravel::Result<Option<StartGitHub>> {
    let sessions = Session::query()
        .filter(Session::runner_id.eq(runner))
        .get()
        .await?;
    let mut owners: Vec<String> = (sessions.iter())
        .flat_map(|session| session.repos.0.iter())
        .filter_map(|repo| super::github_repo(&repo.url))
        .map(|(owner, _)| owner.to_lowercase())
        .collect();
    if owners.is_empty() {
        return Ok(None);
    }
    owners.sort_unstable();
    owners.dedup();
    for_owners(&owners).await
}

/// The account, and the meta to keep: its kind, scopes, owners (itself and its organizations) and
/// repo count; `None` when GitHub refuses the token. The organizations are optional: without
/// `read:org` the account alone is kept.
async fn describe(token: &str, scopes: Vec<String>) -> laravel::Result<Option<(String, Value)>> {
    let response = client::get(format!("{API}/user"))
        .token(token)
        .accept_json()
        .await?;
    if response.status() == 401 {
        return Ok(None);
    }
    if !response.successful() {
        return Err(problem(502, "GitHub didn't say which account this is."));
    }
    // A classic token says its scopes; a fine-grained one says none, and keeps what it came with.
    let scopes = match response.header("x-oauth-scopes") {
        Some(said) if !said.trim().is_empty() => super::scope_list(Some(said)),
        _ => scopes,
    };
    let user: Value = response.json()?;
    let login = user["login"].as_str().unwrap_or_default().to_owned();
    let mut owners = vec![login.clone()];
    match client::get(format!("{API}/user/orgs"))
        .token(token)
        .accept_json()
        .await
    {
        Ok(response) if response.successful() => {
            let orgs: Value = response.json().unwrap_or_default();
            let names = orgs.as_array().into_iter().flatten();
            owners.extend(names.filter_map(|org| org["login"].as_str().map(str::to_owned)));
        }
        _ => tracing::info!(%login, "GitHub didn't list the account's organizations"),
    }
    // ponytail: the repos the account owns, from /user; repos it reaches through its
    // organizations aren't counted. Count /user/repos pages if that matters.
    let repos = user["public_repos"].as_u64().unwrap_or(0)
        + user["total_private_repos"].as_u64().unwrap_or(0);
    let meta = json!({ "login": login, "kind": "user", "scopes": scopes, "owners": owners, "repos": repos,
        "id": user["id"], "name": user["name"] });
    Ok(Some((login, meta)))
}

/// Every connection that loads, first to last; one that no longer decrypts is left out.
async fn rows() -> laravel::Result<Vec<Login>> {
    let ids: Vec<String> = db::table("logins")
        .filter(db::col("agent").eq(NAME))
        .order_by(db::col("priority").asc())
        .pluck("id")
        .await?;
    let mut rows = Vec::with_capacity(ids.len());
    for id in ids {
        if let Some(row) = logins::readable(&id).await {
            rows.push(row);
        }
    }
    Ok(rows)
}

async fn connection(id: &str) -> laravel::Result<Login> {
    match Login::find(id).await? {
        Some(row) if row.agent == NAME => Ok(row),
        _ => Err(problem(404, "No such GitHub connection.")),
    }
}

fn token_of(row: &Login) -> Option<String> {
    row.value.env.get("GH_TOKEN").cloned()
}

fn owners(row: &Login) -> Vec<String> {
    let meta = row.meta.clone().unwrap_or_default();
    serde_json::from_value(meta["owners"].clone()).unwrap_or_else(|_| vec![row.label.clone()])
}

/// Who a job commits as: the account's name, else its login, and its noreply email, which GitHub
/// links to the account. Connections made before Core kept the id get the id-less noreply form.
fn identity(row: &Login) -> GitIdentity {
    let meta = row.meta.clone().unwrap_or_default();
    let login = meta["login"].as_str().unwrap_or(&row.label).to_owned();
    let name = (meta["name"].as_str())
        .filter(|name| !name.trim().is_empty())
        .unwrap_or(&login)
        .to_owned();
    let email = match meta["id"].as_u64() {
        Some(id) => format!("{id}+{login}@users.noreply.github.com"),
        None => format!("{login}@users.noreply.github.com"),
    };
    GitIdentity { name, email }
}

fn scopes(row: &Login) -> Vec<String> {
    let meta = row.meta.clone().unwrap_or_default();
    serde_json::from_value(meta["scopes"].clone()).unwrap_or_default()
}

fn to_api(row: &Login) -> GitHubConnection {
    let meta = row.meta.clone().unwrap_or_default();
    GitHubConnection {
        id: row.id.clone().into(),
        login: row.label.clone(),
        kind: meta["kind"].as_str().unwrap_or("user").to_owned(),
        priority: u32::try_from(row.priority).unwrap_or_default(),
        state: row.state.into(),
        repos: meta["repos"].as_u64().unwrap_or(0),
        owners: owners(row),
        scopes: scopes(row),
    }
}
