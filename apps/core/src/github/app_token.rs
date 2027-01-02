//! What a session's job gets to reach GitHub (story 3.5). With Ainkrad's GitHub App set up and
//! installed for the session's repos, a token that lasts an hour, reaches only those repos and may
//! only do what [`mint`] asks for, instead of the person's own: the agent runs as the same user as
//! `gh`, so whatever the job holds, it can read. Only a start and a push fall back to the person's
//! own token; a renewal sends the App's or nothing. Core's own calls to GitHub keep the person's.

use std::collections::BTreeMap;

use ainkrad_protocol::link::{Down, GitHub as StartGitHub};
use laravel::db;
use laravel::model::update;
use serde_json::{Value, json};

use super::{connections, github_repo};
use crate::config::services::GitHub;
use crate::event_log;
use crate::hub::Hub;
use crate::models::{Device, Session, State};

mod mint;

const TOO_OLD: &str = "This machine's Ainkrad is too old to renew a one-hour token; update it.";

/// The App's id and key path, when Core is told of the App; why it can't be used when told half.
fn app() -> Option<Result<(String, String), String>> {
    let section = laravel::config().section::<GitHub>().clone();
    let set = |value: Option<String>| {
        value
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty())
    };
    match (set(section.app_id), set(section.app_key_path)) {
        (None, None) => None,
        (Some(id), Some(key)) => Some(Ok((id, key))),
        _ => Some(Err(
            "The GitHub App needs both its id and its private key's path.".to_owned(),
        )),
    }
}

/// Core's log says at its start that the App it was told of can't be used, rather than leave it to
/// the first session.
pub async fn check_key() {
    let why = match app() {
        None => return,
        Some(Err(why)) => Some(why),
        Some(Ok((id, key))) => mint::unusable(&id, &key).await,
    };
    if let Some(reason) = why {
        tracing::warn!(
            %reason,
            "the GitHub App can't be used: sessions get the person's own GitHub token"
        );
    }
}

/// The session's GitHub repos as `owner` and name, first to last.
fn repos(session: &Session) -> Vec<(String, String)> {
    (session.repos.0.iter())
        .filter_map(|repo| github_repo(&repo.url))
        .collect()
}

/// No token at all, and still the person's name and email on the agent's commits.
fn identity_only(person: StartGitHub) -> StartGitHub {
    StartGitHub {
        identity: person.identity,
        ..StartGitHub::default()
    }
}

/// `person`'s login with the App's tokens in place of theirs, one per repo owner, ending when the
/// first of them does; and whether GitHub made any just now.
async fn app_login(
    app: Result<(String, String), String>,
    repos: &[(String, String)],
    person: &StartGitHub,
) -> Result<(StartGitHub, bool), String> {
    let (app, key) = app?;
    let mut owners: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for (owner, repo) in repos {
        (owners.entry(owner.to_lowercase()).or_default()).push(repo.clone());
    }
    let mut tokens = BTreeMap::new();
    let (mut ends, mut new) = (i64::MAX, false);
    for (owner, names) in &owners {
        let own = person.owners.get(owner).unwrap_or(&person.token);
        let Ok(Some(id)) = connections::id_of(own).await else {
            return Err("No GitHub account is connected and ready.".to_owned());
        };
        let made = mint::token(&app, &key, (&id, own), owner, names).await?;
        ends = ends.min(made.ends);
        new |= made.new;
        tokens.insert(owner.clone(), made.token);
    }
    let first = repos.first().map(|(owner, _)| owner.to_lowercase());
    let Some(token) = first.and_then(|owner| tokens.get(&owner).cloned()) else {
        return Err("The session has no GitHub repo.".to_owned());
    };
    // With one owner, one token reaches everything.
    if tokens.len() == 1 {
        tokens.clear();
    }
    let login = StartGitHub {
        token,
        owners: tokens,
        identity: person.identity.clone(),
        expires_at: Some(u64::try_from(ends).unwrap_or_default()),
    };
    Ok((login, new))
}

/// The GitHub login a session starts with: the App's tokens when Core has the App and the machine
/// can renew them, else the person's own. With the App and no GitHub repo, no token. Never
/// fails because GitHub gave no token.
pub async fn for_session_start(
    session: &Session,
    wanted: &[String],
) -> laravel::Result<Option<StartGitHub>> {
    let Some(person) = connections::for_owners(wanted).await? else {
        return Ok(None);
    };
    let Some(app) = app() else {
        return Ok(Some(person));
    };
    let repos = repos(session);
    if repos.is_empty() {
        let line = "GitHub: none, because this AI Session has no GitHub repo.".to_owned();
        record(session, line, json!({ "kind": "none" }), false).await?;
        return Ok(Some(identity_only(person)));
    }
    let renews = (Device::find(&session.runner_id).await?)
        .is_some_and(|machine| machine.renews_github == Some(true));
    let made = match renews {
        true => app_login(app, &repos, &person).await,
        false => Err(TOO_OLD.to_owned()),
    };
    match made {
        Ok((login, new)) => {
            record_app(session, &repos, new).await?;
            Ok(Some(login))
        }
        Err(reason) => {
            tracing::warn!(
                session = %session.id,
                %reason,
                "the session starts with the person's own GitHub token"
            );
            let line = format!("GitHub: your account. {reason}");
            let data = json!({ "kind": "person", "reason": reason });
            record(session, line, data, false).await?;
            Ok(Some(person))
        }
    }
}

/// The GitHub login for one push Core was asked for: the App's token when there is one (any
/// machine can, for a token that short-lived job outlives), else the person's own.
pub async fn for_push(
    session: &Session,
    wanted: &[String],
) -> laravel::Result<Option<StartGitHub>> {
    let Some(person) = connections::for_owners(wanted).await? else {
        return Ok(None);
    };
    let Some(app) = app() else {
        return Ok(Some(person));
    };
    // Only the pushed repo's owner: `person` holds the token of that account and no other.
    let repos: Vec<_> = (repos(session).into_iter())
        .filter(|(owner, _)| wanted.iter().any(|w| w.eq_ignore_ascii_case(owner)))
        .collect();
    if repos.is_empty() {
        return Ok(Some(identity_only(person)));
    }
    match app_login(app, &repos, &person).await {
        Ok((login, new)) => {
            // The session's own line stays: this token is the push's, not its job's.
            if new {
                event_log::append("github.session_token", &session.id, app_event(&repos)).await?;
            }
            Ok(Some(login))
        }
        Err(reason) => {
            tracing::warn!(
                session = %session.id,
                %reason,
                "the push goes with the person's own GitHub token"
            );
            Ok(Some(person))
        }
    }
}

/// A machine's `session.github`: the token it holds for `session` is about to end. Answered only
/// for a live session of that machine, and only with the App's tokens: when there are none, the
/// machine keeps what it has until it ends and asks again.
pub async fn refresh(runner: &str, session: &str) -> laravel::Result<()> {
    let Some(session) = Session::find(session).await? else {
        return Ok(());
    };
    let over = matches!(session.state, State::Ended | State::Failed);
    if session.runner_id != runner || session.deleted_at.is_some() || over {
        return Ok(());
    }
    let repos = repos(&session);
    if repos.is_empty() {
        return Ok(());
    }
    // A machine only asks for a token that ends, so the session had the App's: say why no more.
    let Some(app) = app() else {
        return not_renewed(&session, "The GitHub App is no longer set up on Core.").await;
    };
    let owners: Vec<String> = repos.iter().map(|(owner, _)| owner.clone()).collect();
    let Some(person) = connections::for_owners(&owners).await? else {
        return not_renewed(&session, "No GitHub account is connected and ready.").await;
    };
    match app_login(app, &repos, &person).await {
        Ok((github, new)) => {
            record_app(&session, &repos, new).await?;
            let frame = Down::SessionGitHub {
                session_id: session.id.clone().into(),
                github,
            };
            laravel::resolve::<Hub>().await?.send(runner, frame).await;
        }
        Err(reason) => not_renewed(&session, &reason).await?,
    }
    Ok(())
}

async fn not_renewed(session: &Session, reason: &str) -> laravel::Result<()> {
    tracing::warn!(session = %session.id, %reason, "couldn't renew the GitHub token");
    let line = format!("GitHub: the one-hour token couldn't be renewed. {reason}");
    let data = json!({ "kind": "failed", "reason": reason });
    record(session, line, data, false).await
}

async fn record_app(
    session: &Session,
    repos: &[(String, String)],
    new: bool,
) -> laravel::Result<()> {
    let names: Vec<&str> = repos.iter().map(|(_, repo)| repo.as_str()).collect();
    let line = format!("GitHub: a one-hour token for {}", names.join(", "));
    record(session, line, app_event(repos), new).await
}

fn app_event(repos: &[(String, String)]) -> Value {
    let all: Vec<String> = (repos.iter())
        .map(|(owner, repo)| format!("{owner}/{repo}"))
        .collect();
    json!({ "kind": "app", "repos": all })
}

/// Keeps `line` on the session for the person to read. The event log hears of a token made just
/// now, and of a change in what the session has, not of every ask.
async fn record(session: &Session, line: String, data: Value, new: bool) -> laravel::Result<()> {
    db::transaction(async |_| {
        let Some(mut held) = Session::find(&session.id).await? else {
            return Ok(());
        };
        let changed = held.github_access.as_deref() != Some(line.as_str());
        if changed {
            update!(held {
                github_access: Some(line)
            })
            .await?;
            event_log::append("session.updated", &held.id, held.to_api()).await?;
        }
        if changed || new {
            event_log::append("github.session_token", &held.id, data).await?;
        }
        Ok(())
    })
    .await
}
