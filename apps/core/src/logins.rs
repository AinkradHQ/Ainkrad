//! Agent logins held for every machine (E2-9). The owner stores one with `ainkrad login <agent>`
//! or pastes an API key; a machine stores one it made or a copy the agent refreshed. Each
//! `session.start` carries its agent's login. Values are encrypted with APP_KEY and never leave
//! Core except inside a `session.start`.

use std::collections::BTreeMap;

use ainkrad_protocol::api::{LoginInfo, LoginValue};
use ainkrad_protocol::link::Login as StartLogin;
use laravel::db;
use laravel::model::{create, update};

use crate::http::errors::problem;
use crate::models::{Device, Login, Secret};

/// Everything a login may hold, files included: an `auth.json` is a few KB.
const MAX_BYTES: usize = 1 << 20;

/// What `PUT /logins/{agent}` and `PUT /runner/logins/{agent}` change.
pub struct Change {
    pub agent: String,
    pub value: LoginValue,
    /// A machine's refreshed copy: refused when Core already holds a newer version.
    pub base_version: Option<u64>,
}

/// Every stored login, without values.
pub async fn list() -> laravel::Result<Vec<LoginInfo>> {
    let logins = Login::query()
        .filter(Login::kind.ne("oauth"))
        .oldest(Login::name)
        .get()
        .await?;
    Ok(logins.iter().map(info).collect())
}

/// Stores a login and returns its new version.
pub async fn store(change: Change, by: &Device) -> laravel::Result<u64> {
    check_agent(&change.agent)?;
    let (kind, secret) = secret_for(&change.agent, change.value)?;
    db::transaction(async |_| {
        // ponytail: two machines refreshing in the same moment can both pass this check; the
        // later write wins and the earlier copy re-uploads on its next change. Lock the row if
        // that ever matters.
        match Login::find(&change.agent).await? {
            Some(mut login) => {
                if change
                    .base_version
                    .is_some_and(|base| base < version(&login))
                {
                    return Err(problem(409, "Core holds a newer copy of this login."));
                }
                let next = login.version + 1;
                update!(login {
                    kind: kind,
                    value: secret,
                    version: next,
                    updated_by: by.id.clone(),
                })
                .await?;
                crate::event_log::append("login.updated", &login.name, info(&login)).await?;
                Ok(version(&login))
            }
            None => {
                let login = create!(Login {
                    name: change.agent.clone(),
                    kind: kind,
                    value: secret,
                    version: 1,
                    updated_by: by.id.clone(),
                    meta: None,
                })
                .await?;
                crate::event_log::append("login.updated", &login.name, info(&login)).await?;
                Ok(version(&login))
            }
        }
    })
    .await
}

/// Deletes it: machines fall back to their own CLI login.
/// Never loads the row, so one that no longer decrypts (APP_KEY changed) can still go.
pub async fn delete(agent: &str) -> laravel::Result<()> {
    check_agent(agent)?;
    db::transaction(async |_| {
        let deleted = db::table("logins")
            .filter(db::col("name").eq(agent))
            .delete()
            .await?;
        if deleted == 0 {
            return Err(problem(404, "Core holds no login for that agent."));
        }
        // Apps redraw which agents use Core's login.
        crate::event_log::append(
            "login.deleted",
            agent,
            serde_json::json!({ "agent": agent }),
        )
        .await?;
        Ok(())
    })
    .await
}

/// The login a `session.start` for `agent` carries, if Core holds one.
/// A login that doesn't decrypt is left out, so the session still starts on the machine's own
/// login instead of failing.
pub async fn for_start(agent: &str) -> laravel::Result<Option<StartLogin>> {
    if agent == "github" {
        return Ok(None);
    }
    let login = match Login::find(agent).await {
        Ok(Some(login)) => login,
        Ok(None) => return Ok(None),
        Err(error) => {
            tracing::warn!(agent, %error, "left out a login Core can't read; was APP_KEY changed?");
            return Ok(None);
        }
    };
    if login.value.agent != login.name {
        tracing::warn!(agent, "skipped a login stored for another agent");
        return Ok(None);
    }
    Ok(Some(StartLogin {
        version: version(&login),
        env: login.value.env.clone(),
        files: login.value.files.clone(),
    }))
}

fn info(login: &Login) -> LoginInfo {
    LoginInfo {
        agent: login.name.clone(),
        kind: login.kind.clone(),
        version: version(login),
        updated_at: login.updated_at,
        updated_by: login.updated_by.clone().into(),
    }
}

fn version(login: &Login) -> u64 {
    u64::try_from(login.version).unwrap_or_default()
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
