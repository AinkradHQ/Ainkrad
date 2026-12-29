//! Agent accounts held for every machine (E2-9, M2 E3-7 C6). An agent may have several, tried in
//! priority order: a session runs on its agent's first usable account, or one the person pinned.
//! The owner adds one with `ainkrad login <agent>` or pastes an API key; a machine adds one it
//! made, or sends back a copy the agent refreshed. Values are encrypted with APP_KEY and never
//! leave Core except inside a `session.start`.

use std::collections::BTreeMap;

use ainkrad_decide::Ranking;
use ainkrad_protocol::api::{LoginInfo, LoginValue};
use ainkrad_protocol::ids::LoginId;
use ainkrad_protocol::link::Login as StartLogin;
use laravel::db;
use laravel::model::{create, update};
use laravel::time::Timestamp;
use serde_json::json;

use crate::decisions::{self, Before, Made, account, trust};
use crate::event_log;
use crate::http::errors::problem;
use crate::models::{AccountState, Device, Level, Login, Secret};

/// Everything a login may hold, files included: an `auth.json` is a few KB.
const MAX_BYTES: usize = 1 << 20;
/// GitHub's own accounts: they have their own endpoints.
const GITHUB: &str = "github";

/// Every agent account, by agent and priority, without values.
pub async fn list() -> laravel::Result<Vec<LoginInfo>> {
    let accounts = Login::query()
        .filter(Login::agent.ne(GITHUB))
        .oldest(Login::agent)
        .oldest(Login::priority)
        .get()
        .await?;
    Ok(accounts.iter().map(Login::to_api).collect())
}

/// Adds an account after the agent's others. Without a label it is "Account N".
pub async fn add(
    agent: String,
    label: Option<String>,
    value: LoginValue,
    by: &Device,
) -> laravel::Result<LoginInfo> {
    check_agent(&agent)?;
    let (kind, secret) = secret_for(&agent, value)?;
    db::transaction(async |_| {
        let order = locked_order(&agent).await?;
        let place = order.len() + 1;
        let account = create!(Login {
            id: String::from(LoginId::generate()),
            agent: agent.clone(),
            label: label.clone().unwrap_or_else(|| format!("Account {place}")),
            priority: i32::try_from(place).unwrap_or(i32::MAX),
            state: AccountState::Ready,
            limited_until: None,
            kind: kind.clone(),
            value: secret.clone(),
            version: 1,
            updated_by: by.id.clone(),
            meta: None,
        })
        .await?;
        event_log::append("login.updated", &account.id, account.to_api()).await?;
        Ok(account.to_api())
    })
    .await
}

/// A machine's refreshed copy of an account. Refused when Core holds a newer version. Returns
/// the new version.
pub async fn refresh(
    id: &str,
    value: LoginValue,
    base_version: Option<u64>,
    by: &Device,
) -> laravel::Result<u64> {
    db::transaction(async |_| {
        // ponytail: two machines refreshing in the same moment can both pass this check; the
        // later write wins and the earlier copy re-uploads on its next change. Lock the row if
        // that ever matters.
        let mut account = agent_account(id).await?;
        let (kind, secret) = secret_for(&account.agent, value)?;
        let version = u64::try_from(account.version).unwrap_or_default();
        if base_version.is_some_and(|base| base < version) {
            return Err(problem(409, "Core holds a newer copy of this login."));
        }
        let next = account.version + 1;
        update!(account {
            kind: kind,
            value: secret,
            version: next,
            updated_by: by.id.clone(),
        })
        .await?;
        event_log::append("login.updated", &account.id, account.to_api()).await?;
        Ok(version + 1)
    })
    .await
}

/// Logs in to an account again: its value is replaced, its label and place kept, and it is ready
/// again.
pub async fn replace(
    id: &str,
    agent: &str,
    value: LoginValue,
    by: &Device,
) -> laravel::Result<LoginInfo> {
    db::transaction(async |_| {
        let mut account = agent_account(id).await?;
        if account.agent != agent {
            return Err(problem(422, "That account belongs to another agent."));
        }
        let (kind, secret) = secret_for(&account.agent, value)?;
        let next = account.version + 1;
        update!(account {
            kind: kind,
            value: secret,
            version: next,
            state: AccountState::Ready,
            limited_until: None,
            updated_by: by.id.clone(),
        })
        .await?;
        event_log::append("login.updated", &account.id, account.to_api()).await?;
        Ok(account.to_api())
    })
    .await
}

/// Renames an account, or moves it to `priority` (1 first; past the end is last), numbering the
/// agent's other accounts again around it.
pub async fn edit(
    id: &str,
    label: Option<String>,
    priority: Option<u32>,
) -> laravel::Result<LoginInfo> {
    db::transaction(async |_| {
        let mut account = agent_account(id).await?;
        if let Some(label) = label {
            update!(account { label }).await?;
        }
        if let Some(priority) = priority {
            place(&account.agent, id, priority).await?;
        }
        let account = agent_account(id).await?;
        event_log::append("login.updated", &account.id, account.to_api()).await?;
        Ok(account.to_api())
    })
    .await
}

/// Deletes an account; with none left, machines fall back to their own CLI login. Never loads
/// the row, so one that no longer decrypts (APP_KEY changed) can still go.
pub async fn delete(id: &str) -> laravel::Result<()> {
    db::transaction(async |_| {
        let agent: Option<String> = db::table("logins")
            .filter(db::col("id").eq(id) & db::col("agent").ne(GITHUB))
            .value("agent")
            .await?;
        let Some(agent) = agent else {
            return Err(problem(404, "Core holds no such account."));
        };
        lock(&agent).await?;
        db::table("logins")
            .filter(db::col("id").eq(id))
            .delete()
            .await?;
        renumber(&locked_order(&agent).await?).await?;
        event_log::append("login.deleted", id, json!({ "id": id, "agent": agent })).await?;
        Ok(())
    })
    .await
}

/// The account a session of `agent` uses, other than `except`: decided by [`account`] and
/// recorded under `session` when one is given. One that no longer decrypts is skipped. True
/// with it: the choice waits for the person's answer, which only a session that hasn't started
/// (no `except`) can do.
pub async fn first_usable(
    agent: &str,
    except: Option<&str>,
    session: Option<&str>,
) -> laravel::Result<(Option<Login>, bool)> {
    if agent == GITHUB {
        return Ok((None, false));
    }
    let level = trust::level(&account::KIND).await;
    // Nothing to record and the code from before still chooses: only it runs.
    if level == Level::Watch && session.is_none() {
        return Ok((first_usable_before(agent, except).await?, false));
    }
    let (facts, accounts) = account::facts(agent, except).await?;
    // No account at all is nothing to decide: the agent runs on the machine's own login.
    if facts.accounts.is_empty() {
        return Ok((None, false));
    }
    let ranking = account::decide(&facts);
    let before = match level {
        Level::Watch => Some(first_usable_before(agent, except).await?),
        Level::Suggest | Level::Act => None,
    };
    let mut waits = false;
    if let Some(session) = session {
        waits = decisions::record(Made {
            kind: &account::KIND,
            subject: Some(session),
            level,
            decider: "rules",
            pick: ranking.chosen.clone(),
            can_wait: except.is_none(),
            facts: &facts,
            ranking: &ranking,
            before: (before.as_ref())
                .map(|account| Before::of(Ok(account.as_ref().map(|account| account.id.as_str())))),
        })
        .await;
    }
    let account = match before {
        Some(account) => account,
        None => accounts
            .into_iter()
            .find(|account| Some(&account.id) == ranking.chosen.as_ref()),
    };
    Ok((account, waits))
}

/// Records that the person asked for the account `id` for `session`, beside what the rules
/// would have picked: a choice made without seeing the pick checks the rules.
pub async fn asked_for(agent: &str, id: &str, session: &str) {
    let facts = match account::facts(agent, None).await {
        Ok((facts, _)) => facts,
        Err(error) => {
            tracing::error!(%error, "couldn't read the accounts a person chose among");
            return;
        }
    };
    let own = account::decide(&facts);
    let ranking = Ranking {
        chosen: Some(id.to_owned()),
        blocked: None,
        candidates: own.candidates,
    };
    decisions::record(Made {
        kind: &account::KIND,
        subject: Some(session),
        level: trust::level(&account::KIND).await,
        decider: "human",
        pick: own.chosen,
        can_wait: false,
        facts: &facts,
        ranking: &ranking,
        before: None,
    })
    .await;
}

/// The choice as it was before decisions: what the kind is compared with while it is in shadow.
async fn first_usable_before(agent: &str, except: Option<&str>) -> laravel::Result<Option<Login>> {
    for id in db::table("logins")
        .filter(db::col("agent").eq(agent))
        .order_by(db::col("priority").asc())
        .pluck::<String>("id")
        .await?
    {
        if Some(id.as_str()) == except {
            continue;
        }
        if let Some(account) = readable(&id).await
            && account.usable()
        {
            return Ok(Some(account));
        }
    }
    Ok(None)
}

/// Why a session of `agent` (shown as `name`) can't start: Core has no usable account for it, and
/// machines never fall back to their own login.
pub async fn none_usable(agent: &str, name: &str) -> laravel::Result<laravel::Error> {
    let states = db::table("logins")
        .filter(db::col("agent").eq(agent))
        .pluck::<String>("state")
        .await?;
    let why = if states.is_empty() {
        format!("Add a {name} account first: sessions use Core's accounts (Settings → Logins).")
    } else if states.iter().all(|state| state == "limited") {
        format!(
            "Every {name} account is at its usage limit. Add another account, or try again later."
        )
    } else {
        format!("Log in to {name} again (Settings → Logins): Core's accounts for it were refused.")
    };
    Ok(problem(422, why))
}

/// The account, if it exists and decrypts.
pub async fn readable(id: &str) -> Option<Login> {
    match Login::find(id).await {
        Ok(Some(account)) if account.value.agent == account.agent => Some(account),
        Ok(Some(account)) => {
            tracing::warn!(id, agent = %account.agent, "skipped a login stored for another agent");
            None
        }
        Ok(None) => None,
        Err(error) => {
            tracing::warn!(id, %error, "left out a login Core can't read; was APP_KEY changed?");
            None
        }
    }
}

/// What a `session.start` (or a switch) carries of an account.
pub fn for_start(account: &Login) -> StartLogin {
    StartLogin {
        id: Some(account.id.clone().into()),
        version: u64::try_from(account.version).unwrap_or_default(),
        env: account.value.env.clone(),
        files: account.value.files.clone(),
    }
}

/// Marks the account limited until `until`, or expired (`until` `None`), and says so.
pub async fn mark(account: &mut Login, until: Option<Timestamp>) -> laravel::Result<()> {
    let state = match until {
        Some(_) => AccountState::Limited,
        None => AccountState::Expired,
    };
    update!(account {
        state,
        limited_until: until
    })
    .await?;
    event_log::append("login.updated", &account.id, account.to_api()).await?;
    Ok(())
}

/// A turn on `id` went through: a mark from an earlier refusal or limit no longer holds. Only re-adding
/// the login cleared it, so a refusal that wasn't the account's fault (its folder deleted at a machine
/// restart, 2026-12-26) left it "refused" for good.
pub async fn worked(id: &str) {
    let Some(mut account) = readable(id).await else {
        return;
    };
    if account.state == AccountState::Ready {
        return;
    }
    let cleared = async {
        update!(account {
            state: AccountState::Ready,
            limited_until: None
        })
        .await?;
        event_log::append("login.updated", &account.id, account.to_api()).await
    };
    if let Err(error) = cleared.await {
        tracing::warn!(id, %error, "couldn't clear a login's mark after a turn went through");
    }
}

/// Moves `id` to `priority` among `agent`'s rows (1 first; past the end is last), numbering the
/// others again around it. Call inside a transaction.
pub(crate) async fn place(agent: &str, id: &str, priority: u32) -> laravel::Result<()> {
    let mut order = locked_order(agent).await?;
    order.retain(|other| other != id);
    let at = (priority.max(1) as usize - 1).min(order.len());
    order.insert(at, id.to_owned());
    renumber(&order).await
}

/// An agent account (not GitHub's), or 404.
async fn agent_account(id: &str) -> laravel::Result<Login> {
    match Login::find(id).await? {
        Some(account) if account.agent != GITHUB => Ok(account),
        _ => Err(problem(404, "Core holds no such account.")),
    }
}

/// The agent's account ids in priority order, after [`lock`]ing the agent.
pub(crate) async fn locked_order(agent: &str) -> laravel::Result<Vec<String>> {
    lock(agent).await?;
    db::table("logins")
        .filter(db::col("agent").eq(agent))
        .order_by(db::col("priority").asc())
        .pluck("id")
        .await
}

/// Serializes changes to an agent's order (an add, a move, a delete) until the transaction
/// ends, including an add that a row lock couldn't see coming. Call inside a transaction.
pub(crate) async fn lock(agent: &str) -> laravel::Result<()> {
    let key = format!("logins:{agent}");
    db::query!("SELECT pg_advisory_xact_lock(hashtext({key}))")
        .statement()
        .await?;
    Ok(())
}

/// Gives each id its place in `order` as its priority, from 1.
pub(crate) async fn renumber(order: &[String]) -> laravel::Result<()> {
    for (place, id) in order.iter().enumerate() {
        let priority = i32::try_from(place + 1).unwrap_or(i32::MAX);
        db::table("logins")
            .filter(db::col("id").eq(id.as_str()))
            .update(db::values! { "priority": priority })
            .await?;
    }
    Ok(())
}

/// Turns the logins table from one row per agent into accounts (migration
/// `2026_12_14_000003`): each login so far becomes its agent's first account, labelled
/// "Account 1", or with its GitHub user for GitHub's.
pub async fn make_accounts() -> laravel::Result<()> {
    db::query!(
        "ALTER TABLE logins ADD COLUMN id varchar(255), ADD COLUMN agent varchar(255), \
         ADD COLUMN label varchar(255), ADD COLUMN priority integer NOT NULL DEFAULT 1, \
         ADD COLUMN state varchar(255) NOT NULL DEFAULT 'ready', ADD COLUMN limited_until timestamp(6)"
    )
    .statement()
    .await?;
    let names: Vec<String> = db::table("logins").pluck("name").await?;
    for name in names {
        let id = String::from(LoginId::generate());
        db::query!(
            "UPDATE logins SET id = {id}, agent = name, \
             label = COALESCE(meta->>'login', 'Account 1') WHERE name = {name}"
        )
        .statement()
        .await?;
    }
    db::query!(
        "ALTER TABLE logins DROP CONSTRAINT logins_pkey, DROP COLUMN name, \
         ALTER COLUMN id SET NOT NULL, ALTER COLUMN agent SET NOT NULL, \
         ALTER COLUMN label SET NOT NULL, ADD PRIMARY KEY (id)"
    )
    .statement()
    .await?;
    db::query!("CREATE INDEX logins_agent_priority_index ON logins (agent, priority)")
        .statement()
        .await?;
    Ok(())
}

/// Agent names name a row and a folder on each machine.
fn check_agent(agent: &str) -> laravel::Result<()> {
    // `github` is the GitHub login's row: it has its own endpoints.
    let ok = agent != "github"
        && agent.len() <= 32
        && agent.starts_with(|c: char| c.is_ascii_lowercase() || c.is_ascii_digit())
        && agent
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-');
    if ok {
        Ok(())
    } else {
        Err(problem(
            422,
            "An agent name is lowercase letters, digits and -.",
        ))
    }
}

/// The row's kind and the value to encrypt, checked.
fn secret_for(agent: &str, value: LoginValue) -> laravel::Result<(String, Secret)> {
    let (kind, env, files) = match value {
        LoginValue::Subscription { env, files } => ("subscription", env, files),
        LoginValue::ApiKey { value } => {
            let Some(key) = key_variable(agent) else {
                return Err(problem(
                    422,
                    "Core doesn't know which variable takes this agent's API key.",
                ));
            };
            (
                "api_key",
                BTreeMap::from([(key.to_owned(), value)]),
                BTreeMap::new(),
            )
        }
    };
    if env.is_empty() && files.is_empty() {
        return Err(problem(422, "A login needs at least one variable or file."));
    }
    let size: usize = env
        .iter()
        .chain(&files)
        .map(|(k, v)| k.len() + v.len())
        .sum();
    if size > MAX_BYTES {
        return Err(problem(422, "A login can hold at most 1 MB."));
    }
    if !env.keys().all(|key| is_variable(key)) || env.values().any(String::is_empty) {
        return Err(problem(
            422,
            "Variable names are letters, digits and _, and need a value.",
        ));
    }
    if !files.keys().all(|path| is_relative_path(path)) {
        return Err(problem(
            422,
            "File paths stay inside the login folder: no leading /, no ...",
        ));
    }
    if !files.values().all(|data| is_base64(data)) {
        return Err(problem(422, "File contents are base64."));
    }
    Ok((
        kind.to_owned(),
        Secret {
            agent: agent.to_owned(),
            env,
            files,
        },
    ))
}

/// The variable each agent reads its API key from.
fn key_variable(agent: &str) -> Option<&'static str> {
    match agent {
        "claude" => Some("ANTHROPIC_API_KEY"),
        // Codex takes its key from CODEX_API_KEY, not OPENAI_API_KEY (M0-8).
        "codex" => Some("CODEX_API_KEY"),
        "gemini" => Some("GEMINI_API_KEY"),
        _ => None,
    }
}

fn is_variable(key: &str) -> bool {
    !key.is_empty()
        && !key.starts_with(|c: char| c.is_ascii_digit())
        && key.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
}

fn is_relative_path(path: &str) -> bool {
    !path.is_empty()
        && !path.starts_with('/')
        && path
            .split('/')
            .all(|part| !part.is_empty() && part != "." && part != "..")
}

fn is_base64(data: &str) -> bool {
    data.len().is_multiple_of(4)
        && data.trim_end_matches('=').len() + 2 >= data.len()
        && data
            .trim_end_matches('=')
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '+' || c == '/')
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_stay_inside_the_login_folder() {
        assert!(is_relative_path("auth.json") && is_relative_path("opencode/auth.json"));
        for bad in ["", "/etc/passwd", "../x", "a/../../x", "a//b", "./a"] {
            assert!(!is_relative_path(bad), "{bad}");
        }
    }

    #[test]
    fn base64_and_variables_are_checked() {
        assert!(is_base64("e30=") && is_base64("") && !is_base64("e30") && !is_base64("e3$="));
        assert!(
            is_variable("CLAUDE_CODE_OAUTH_TOKEN") && !is_variable("1A") && !is_variable("A-B")
        );
    }
}
