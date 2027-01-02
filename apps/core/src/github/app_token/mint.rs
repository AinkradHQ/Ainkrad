//! Asking GitHub for the App's installation token on one owner's repos: one ask at a time per App,
//! person, owner and repos, so a burst of the same question makes one token, and a failure is
//! remembered for a minute, so a GitHub that is down is not asked again at every turn.

use std::collections::HashMap;
use std::os::unix::fs::PermissionsExt;
use std::sync::{Arc, Mutex, PoisonError};

use base64::Engine;
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use laravel::container::singleton;
use laravel::http::client;
use laravel::time::{Timestamp, ToSpan};
use ring::rand::SystemRandom;
use ring::signature::{RSA_PKCS1_SHA256, RsaKeyPair};
use serde_json::{Value, json};

use super::super::API;
use super::super::repos::refused;

/// What the App's token may do: push branches, open pull requests, read issues, and read their
/// checks, commit statuses and workflow runs (`gh pr checks`, `gh run view --log`). The App must be
/// granted each. Changing a workflow file needs `workflows`, which is left out on purpose.
const PERMISSIONS: [(&str, &str); 7] = [
    ("contents", "write"),
    ("pull_requests", "write"),
    ("issues", "read"),
    ("metadata", "read"),
    ("checks", "read"),
    ("statuses", "read"),
    ("actions", "read"),
];
/// A token with less than this left, in seconds, is replaced. The machine asks at the same point.
const REUSE_ABOVE: i64 = 600;
/// How long a failure answers for the same question, in seconds.
const REMEMBER: i64 = 60;
const NO_ANSWER: &str = "GitHub didn't answer when Core asked it for the App's token.";
const UNREADABLE: &str = "Core couldn't read the GitHub App's private key.";
const OPEN_KEY: &str = "Others can read the GitHub App's private key; set its mode to 0600.";
const BAD_KEY: &str = "Core couldn't sign with the GitHub App's private key.";
const KEY_REFUSED: &str = "GitHub refused the App's id or private key.";

/// The answer held for one question: a token and when it ends, and a recent failure.
#[derive(Default)]
struct Slot {
    token: Option<(String, i64)>,
    failed: Option<(i64, String)>,
}

/// The answers, by App, person, owner and repos.
#[derive(Default)]
pub struct Minted(Mutex<HashMap<String, Arc<tokio::sync::Mutex<Slot>>>>);

#[singleton]
async fn minted() -> laravel::Result<Minted> {
    Ok(Minted::default())
}

/// A token, when it ends (unix seconds), and whether GitHub made it just now.
pub(super) struct Token {
    pub(super) token: String,
    pub(super) ends: i64,
    pub(super) new: bool,
}

/// The App's token on `repos` (names of one `owner`'s repos), or why there is none, in a sentence.
/// `person` is a connection's id and its token. The token must be able to push to every repo, also
/// before a token made earlier is used again: the App may reach a repo the person no longer can.
/// No error here ever holds the key, the JWT or a token.
pub(super) async fn token(
    app: &str,
    key: &str,
    (id, person): (&str, &str),
    owner: &str,
    repos: &[String],
) -> Result<Token, String> {
    let mut names: Vec<String> = repos.iter().map(|repo| repo.to_lowercase()).collect();
    names.sort_unstable();
    names.dedup();
    let place = format!("{app}/{id}/{}/{}", owner.to_lowercase(), names.join(","));
    let cache = laravel::resolve::<Minted>()
        .await
        .map_err(|_| NO_ANSWER.to_owned())?;
    let asked = now();
    let slot = {
        let mut all = cache.0.lock().unwrap_or_else(PoisonError::into_inner);
        // Drops answers that are no use any more, unless someone is waiting on them.
        all.retain(|_, slot| {
            Arc::strong_count(slot) > 1
                || (slot.try_lock()).is_ok_and(|slot| {
                    (slot.token.as_ref()).is_some_and(|(_, ends)| *ends > asked)
                        || (slot.failed.as_ref()).is_some_and(|(at, _)| asked - at < REMEMBER)
                })
        });
        Arc::clone(all.entry(place).or_default())
    };
    let mut slot = slot.lock().await;
    // Read again: the wait for another's ask may have taken a while.
    let now = now();
    if let Some((at, why)) = &slot.failed
        && now - at < REMEMBER
    {
        return Err(why.clone());
    }
    let answer = match &slot.token {
        Some((token, ends)) if ends - now > REUSE_ABOVE => {
            let (token, ends) = (token.clone(), *ends);
            let pushes = can_push_all(person, owner, repos).await;
            pushes.map(|()| Token {
                token,
                ends,
                new: false,
            })
        }
        _ => {
            let made = make(app, key, person, owner, repos, &names, now).await;
            made.map(|(token, ends)| Token {
                token,
                ends,
                new: true,
            })
        }
    };
    match &answer {
        Ok(made) => {
            slot.token = Some((made.token.clone(), made.ends));
            slot.failed = None;
        }
        Err(why) => slot.failed = Some((self::now(), why.clone())),
    }
    answer
}

fn now() -> i64 {
    laravel::now().timestamp().as_second()
}

/// Why the key at `path` can't be used for `app`, if it can't: for a line in Core's log at start.
pub(super) async fn unusable(app: &str, path: &str) -> Option<String> {
    match read_key(path).await {
        Ok(pem) => app_jwt(app, &pem, 0).is_none().then(|| BAD_KEY.to_owned()),
        Err(why) => Some(why),
    }
}

/// The key file's content. One that others can read is refused: a session's agent on the same
/// machine, as another user, must not be able to take it.
async fn read_key(path: &str) -> Result<String, String> {
    let file = tokio::fs::metadata(path)
        .await
        .map_err(|_| UNREADABLE.to_owned())?;
    // A pipe or a device would never finish being read.
    if !file.is_file() {
        return Err(UNREADABLE.to_owned());
    }
    if file.permissions().mode() & 0o077 != 0 {
        return Err(OPEN_KEY.to_owned());
    }
    tokio::fs::read_to_string(path)
        .await
        .map_err(|_| UNREADABLE.to_owned())
}

async fn make(
    app: &str,
    key: &str,
    person: &str,
    owner: &str,
    repos: &[String],
    names: &[String],
    now: i64,
) -> Result<(String, i64), String> {
    let Some(first) = repos.first() else {
        return Err("The session has no GitHub repo.".to_owned());
    };
    let pem = read_key(key).await?;
    let jwt = app_jwt(app, &pem, now).ok_or_else(|| BAD_KEY.to_owned())?;
    can_push_all(person, owner, repos).await?;
    ask(&jwt, owner, first, names).await
}

async fn can_push_all(person: &str, owner: &str, repos: &[String]) -> Result<(), String> {
    for repo in repos {
        can_push(person, owner, repo).await?;
    }
    Ok(())
}

/// The person's own token can push to `owner/repo`.
async fn can_push(person: &str, owner: &str, repo: &str) -> Result<(), String> {
    let found = client::get(format!("{API}/repos/{owner}/{repo}"))
        .token(person)
        .accept_json()
        .timeout(10.seconds())
        .await
        .map_err(|_| NO_ANSWER.to_owned())?;
    match found.status().as_u16() {
        200 => {
            let body: Value = found.json().map_err(|_| NO_ANSWER.to_owned())?;
            if body["permissions"]["push"].as_bool() == Some(true) {
                Ok(())
            } else {
                Err(format!("Your GitHub account can't push to {owner}/{repo}."))
            }
        }
        401 => {
            if let Err(error) = refused(person).await {
                tracing::warn!(%error, "couldn't mark a refused GitHub connection");
            }
            Err("GitHub refused your account's token.".to_owned())
        }
        403 => Err(format!(
            "GitHub refused the check of your access to {owner}/{repo}."
        )),
        404 => Err(format!("Your GitHub account can't open {owner}/{repo}.")),
        _ => Err(NO_ANSWER.to_owned()),
    }
}

/// Asks GitHub for the App's installation on `owner`, then for a token on `names` there.
async fn ask(
    jwt: &str,
    owner: &str,
    repo: &str,
    names: &[String],
) -> Result<(String, i64), String> {
    let found = client::get(format!("{API}/repos/{owner}/{repo}/installation"))
        .token(jwt)
        .accept_json()
        .timeout(10.seconds())
        .await
        .map_err(|_| NO_ANSWER.to_owned())?;
    let installation = match found.status().as_u16() {
        200 => (found.json::<Value>().ok())
            .and_then(|body| body["id"].as_u64())
            .ok_or_else(|| NO_ANSWER.to_owned())?,
        401 => return Err(KEY_REFUSED.to_owned()),
        404 => return Err(format!("The GitHub App isn't installed on {owner}/{repo}.")),
        _ => return Err(NO_ANSWER.to_owned()),
    };
    let permissions: serde_json::Map<String, Value> = (PERMISSIONS.iter())
        .map(|(name, level)| ((*name).to_owned(), json!(level)))
        .collect();
    let made = client::post(format!(
        "{API}/app/installations/{installation}/access_tokens"
    ))
    .token(jwt)
    .accept_json()
    .timeout(10.seconds())
    .json(json!({ "repositories": names, "permissions": permissions }))
    .await
    .map_err(|_| NO_ANSWER.to_owned())?;
    match made.status().as_u16() {
        200 | 201 => {}
        401 => return Err(KEY_REFUSED.to_owned()),
        422 => {
            return Err(
                "The GitHub App's installation lacks one of the repos or permissions.".to_owned(),
            );
        }
        _ => return Err(NO_ANSWER.to_owned()),
    }
    let body: Value = made.json().map_err(|_| NO_ANSWER.to_owned())?;
    let ends = (body["expires_at"].as_str())
        .and_then(|at| at.parse::<Timestamp>().ok())
        .map(Timestamp::as_second);
    match (body["token"].as_str(), ends) {
        (Some(token), Some(ends)) => Ok((token.to_owned(), ends)),
        _ => Err(NO_ANSWER.to_owned()),
    }
}

/// The App's own proof of who it is (RS256): back-dated a minute for clock drift, good for eight
/// more. `pem` is the key as GitHub hands it out (PKCS#1), or PKCS#8.
fn app_jwt(app: &str, pem: &str, now: i64) -> Option<String> {
    let body: String = (pem.lines().map(str::trim))
        .filter(|line| !line.starts_with("-----"))
        .collect();
    let der = STANDARD.decode(body).ok()?;
    let key = RsaKeyPair::from_der(&der)
        .or_else(|_| RsaKeyPair::from_pkcs8(&der))
        .ok()?;
    let claims = json!({ "iat": now - 60, "exp": now + 480, "iss": app });
    let signed = format!(
        "{}.{}",
        URL_SAFE_NO_PAD.encode(r#"{"alg":"RS256","typ":"JWT"}"#),
        URL_SAFE_NO_PAD.encode(claims.to_string())
    );
    let mut signature = vec![0; key.public().modulus_len()];
    key.sign(
        &RSA_PKCS1_SHA256,
        &SystemRandom::new(),
        signed.as_bytes(),
        &mut signature,
    )
    .ok()?;
    Some(format!("{signed}.{}", URL_SAFE_NO_PAD.encode(signature)))
}
