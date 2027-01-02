//! GitHub access (E3-12), always Core's. Each job that reaches GitHub (an AI Session, a push, a
//! terminal, Core's daily clean) gets Core's tokens in its frame, written to its own folder
//! `<state>/github/<job>/` (0700, files 0600) and removed with it: the machine keeps no GitHub
//! login of its own. git then runs with a config that clears any machine-wide
//! helper for github.com and asks `ainkrad git-credential` instead, which answers with the token
//! for github.com only, the token for the repo's owner when Core sent one per owner (`owners`,
//! one `owner token` per line); `gh` gets a config folder of its own and runs through `bin/gh`,
//! which hands it the token of the repo's owner (`-R owner/repo`, else the folder's origin), else
//! the job's. The token is in no job's environment: there every program the job starts (a
//! package's install script, a test) would inherit it, and `env` would print it. Only a terminal,
//! the person's own shell, has `GH_TOKEN`. Without a token github.com gets nothing, never the
//! machine's own login.
//!
//! ponytail: the files are still the job's to read (0600, outside its worktree, so a read asks
//! in a mode that asks): `gh` and git run as the same user. Out of reach for good means a
//! sandbox. With a GitHub App on Core, what a session can read lasts an hour and reaches only its
//! repos; it asks for the next one before then ([`ending`]), and a terminal in the session's folder
//! gets that token too. A project's or a machine's own terminal keeps the person's.

use std::collections::BTreeMap;
use std::fs;
use std::io::{BufRead, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use ainkrad_protocol::link::GitHub;

const HELPER_KEY: &str = "credential.https://github.com.helper";
/// git gives the helper the repo's path (`owner/repo.git`), so it can pick the owner's token.
const PATH_KEY: &str = "credential.https://github.com.useHttpPath";

fn token_file(folder: &Path) -> PathBuf {
    folder.join("token")
}

/// Beside the token: `owner token` per line, for repos of other owners.
fn owners_file(token_file: &Path) -> PathBuf {
    token_file.with_file_name("owners")
}

/// Beside the token: the account's name and email, one per line, which the job commits as.
fn identity_file(token_file: &Path) -> PathBuf {
    token_file.with_file_name("identity")
}

/// Beside the token: when it ends, in unix seconds; absent for one that doesn't.
fn expires_file(token_file: &Path) -> PathBuf {
    token_file.with_file_name("expires")
}

/// A token with less than this left, in seconds, is asked for again; Core replaces it from the
/// same point.
const ASK_WITHIN: u64 = 600;

/// Whether the token in a job's `folder` ends soon, or has ended.
pub(crate) fn ending(folder: &Path) -> bool {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |since| since.as_secs());
    fs::read_to_string(expires_file(&token_file(folder)))
        .ok()
        .and_then(|at| at.parse::<u64>().ok())
        .is_some_and(|at| at <= now.saturating_add(ASK_WITHIN))
}

/// Writes `content` to `file` with `mode` whole: replaced, not rewritten in place, so a git or a
/// shell reading it at this moment reads all of it.
pub(crate) fn write_whole(file: &Path, content: &str, mode: u32) -> std::io::Result<()> {
    // Its own name: a new token can be written while a resumed session writes the same file.
    static WRITES: AtomicU64 = AtomicU64::new(0);
    let n = WRITES.fetch_add(1, Ordering::Relaxed);
    let fresh = file.with_extension(format!("new{}-{n}", std::process::id()));
    // A leftover would keep its own mode: `mode` applies only to a file being made.
    remove(&fresh)?;
    fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(mode)
        .open(&fresh)?
        .write_all(content.as_bytes())?;
    fs::rename(fresh, file)
}

/// `bin/gh`: picks the token of the owner `gh` works on, else the job's own, then runs the real
/// `gh` (the next one on `PATH`) with it. Tokens stay in the folder's files, never in the script.
fn shim(folder: &Path) -> String {
    let folder = quote(folder);
    format!(
        r#"#!/bin/sh
# Ainkrad: gh with Core's token for the repo's owner.
dir={folder}
repo= prev=
for a in "$@"; do
  case "$prev" in -R|--repo) repo=$a ;; esac
  case "$a" in --repo=*) repo=${{a#--repo=}} ;; -R?*) repo=${{a#-R}} ;; esac
  prev=$a
done
[ -n "$repo" ] || repo=$(git remote get-url origin 2>/dev/null)
owner=$(printf '%s' "$repo" | sed -E 's#^(https://|ssh://)?(git@)?github\.com[:/]##; s#/.*##' | tr 'A-Z' 'a-z')
token=$(awk -v o="$owner" '$1 == o {{ print $2 }}' "$dir/owners" 2>/dev/null)
[ -n "$token" ] || token=$(cat "$dir/token" 2>/dev/null)
[ -n "$token" ] && GH_TOKEN=$token && export GH_TOKEN
set -f; IFS=:; path=
for d in $PATH; do [ "$d" = "$dir/bin" ] || path=${{path:+$path:}}$d; done
unset IFS; PATH=$path
command -v gh >/dev/null 2>&1 || {{
  echo "gh isn't installed on this machine, so nothing here can reach GitHub's pull requests or CI." >&2
  echo "Install it there (macOS: brew install gh; Debian or Ubuntu: sudo apt install gh), then try again." >&2
  exit 127
}}
exec gh "$@"
"#
    )
}

fn remove(file: &Path) -> std::io::Result<()> {
    match fs::remove_file(file) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
        _ => Ok(()),
    }
}

/// A job's own GitHub folder: `github/<job>`, the job a session's or a terminal's id, `clean`, or
/// a push's `push-<req>`.
pub(crate) fn folder(state: &Path, job: &str) -> PathBuf {
    state.join("github").join(job)
}

/// A job's GitHub folder, removed when the job is done (this is dropped).
pub(crate) struct Held(pub(crate) PathBuf);

/// Writes the tokens of a job that lasts as long as the returned [`Held`].
pub(crate) fn hold(state: &Path, job: &str, github: Option<&GitHub>) -> std::io::Result<Held> {
    let held = Held(folder(state, job));
    apply(&held.0, github, false)?;
    Ok(held)
}

impl Drop for Held {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// Removes a job's GitHub folder, once it is done.
pub(crate) fn forget(state: &Path, job: &str) {
    match fs::remove_dir_all(folder(state, job)) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
            tracing::warn!(job, error = %e, "couldn't remove a GitHub login");
        }
        _ => {}
    }
}

/// Removes the GitHub folders of jobs the machine no longer runs (all but `keep`), as a crash or
/// a restart leaves them: no terminal, push or clean outlives the machine process.
pub(crate) fn forget_all_but(state: &Path, keep: &[&str]) {
    for entry in fs::read_dir(state.join("github"))
        .into_iter()
        .flatten()
        .flatten()
    {
        let name = entry.file_name();
        let job = name.to_string_lossy();
        if !keep.contains(&job.as_ref()) {
            forget(state, &job);
        }
    }
}

/// The job's own token, for a terminal's `GH_TOKEN`.
pub(crate) fn token(folder: &Path) -> Option<String> {
    fs::read_to_string(token_file(folder))
        .ok()
        .filter(|token| !token.trim().is_empty())
}

/// Every token in a job's folder, so its logs can hide them.
pub(crate) fn tokens(folder: &Path) -> Vec<String> {
    let file = token_file(folder);
    let owners = fs::read_to_string(owners_file(&file)).unwrap_or_default();
    (fs::read_to_string(&file).ok().into_iter())
        .chain(
            owners
                .lines()
                .filter_map(|line| line.split_once(' '))
                .map(|(_, t)| t.to_owned()),
        )
        .collect()
}

/// Writes the token a job's frame carries into its `folder`, or removes it when the frame
/// carries none (Core has no connection for the owner). A resumed session has no start, so it
/// keeps what is there, with this version's `bin/gh`: one written by an older machine counted on
/// `GH_TOKEN` in the environment.
pub(crate) fn apply(folder: &Path, github: Option<&GitHub>, resumed: bool) -> std::io::Result<()> {
    let file = token_file(folder);
    match github {
        Some(github) => {
            fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(folder)?;
            let owners: String = (github.owners.iter())
                .map(|(owner, token)| format!("{} {token}\n", owner.to_lowercase()))
                .collect();
            write_whole(&owners_file(&file), &owners, 0o600)?;
            match &github.identity {
                Some(who) => {
                    let lines = format!("{}\n{}\n", who.name.trim(), who.email.trim());
                    write_whole(&identity_file(&file), &lines, 0o600)?;
                }
                None => remove(&identity_file(&file))?,
            }
            let bin = folder.join("bin");
            fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(&bin)?;
            write_whole(&bin.join("gh"), &shim(folder), 0o700)?;
            write_whole(&file, &github.token, 0o600)?;
            // After the token, so a failed write leaves the old end and it is asked for again.
            match github.expires_at {
                Some(at) => write_whole(&expires_file(&file), &at.to_string(), 0o600),
                None => remove(&expires_file(&file)),
            }
        }
        None if resumed => match folder.join("bin/gh") {
            gh if gh.exists() => write_whole(&gh, &shim(folder), 0o700),
            _ => Ok(()),
        },
        None => {
            remove(&owners_file(&file))?;
            remove(&identity_file(&file))?;
            remove(&expires_file(&file))?;
            remove(&file)
        }
    }
}

/// The variables that give github.com the tokens in a job's `folder`, through `ainkrad` at `exe`.
/// GitHub access is Core's: without a job's tokens (no `folder`, or Core sent none) git and `gh`
/// get none, never the machine's own (its keychain, its `gh` login), so a private repo fails with
/// a clear "connect GitHub" rather than working on one machine only.
pub fn env(folder: Option<&Path>, exe: &Path) -> BTreeMap<String, String> {
    let mut env = BTreeMap::from([
        ("GIT_CONFIG_COUNT".into(), "1".into()),
        ("GIT_CONFIG_KEY_0".into(), HELPER_KEY.into()),
        // Empty: forgets any helper the machine has for github.com, such as the keychain.
        ("GIT_CONFIG_VALUE_0".into(), String::new()),
    ]);
    let Some(folder) = folder else {
        return env;
    };
    let file = token_file(folder);
    // `gh` reads its login from here, not the machine user's.
    env.insert(
        "GH_CONFIG_DIR".into(),
        folder.join("gh").to_string_lossy().into_owned(),
    );
    // The GitHub account's name and email, so the agent's commits are the person's, not
    // "Claude <noreply@anthropic.com>" on a machine with no git identity (2026-12-25 walk).
    if let Ok(lines) = fs::read_to_string(identity_file(&file))
        && let [name, email] = lines.lines().collect::<Vec<_>>()[..]
    {
        for key in ["GIT_AUTHOR_NAME", "GIT_COMMITTER_NAME"] {
            env.insert(key.into(), name.to_owned());
        }
        for key in ["GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"] {
            env.insert(key.into(), email.to_owned());
        }
    }
    if file.exists() {
        let helper = format!("!{} git-credential {}", quote(exe), quote(&file));
        env.extend([
            ("GIT_CONFIG_COUNT".into(), "3".into()),
            ("GIT_CONFIG_KEY_1".into(), HELPER_KEY.into()),
            ("GIT_CONFIG_VALUE_1".into(), helper),
            ("GIT_CONFIG_KEY_2".into(), PATH_KEY.into()),
            ("GIT_CONFIG_VALUE_2".into(), "true".into()),
        ]);
        // `gh` runs through `bin/gh`, which picks the token of the repo's owner.
        let bin = folder.join("bin");
        if bin.join("gh").exists() {
            let path = format!("{}:{}", bin.display(), crate::tools::path());
            env.insert("PATH".into(), path);
        }
    }
    env
}

/// Adds one git setting to the `GIT_CONFIG_*` variables in `env`.
pub(crate) fn set(env: &mut BTreeMap<String, String>, key: &str, value: &str) {
    let count: usize = (env.get("GIT_CONFIG_COUNT")).map_or(0, |count| count.parse().unwrap_or(0));
    env.insert(format!("GIT_CONFIG_KEY_{count}"), key.to_owned());
    env.insert(format!("GIT_CONFIG_VALUE_{count}"), value.to_owned());
    env.insert("GIT_CONFIG_COUNT".into(), (count + 1).to_string());
}

/// For a shell: one argument, whatever the path holds.
pub(crate) fn quote(path: &Path) -> String {
    format!("'{}'", path.to_string_lossy().replace('\'', r"'\''"))
}

/// `ainkrad git-credential <token file> <action>`: git's credential helper protocol. For `get`
/// on `https://github.com` it answers with the token for the repo's owner, else the job's token;
/// for any other host, or `store`/`erase`, it says nothing, so git goes on as if it weren't there.
pub fn credential(
    token_file: &Path,
    action: &str,
    input: impl BufRead,
    mut out: impl Write,
) -> std::io::Result<()> {
    if action != "get" {
        return Ok(());
    }
    let asked: BTreeMap<String, String> = input
        .lines()
        .map_while(Result::ok)
        .take_while(|line| !line.is_empty())
        .filter_map(|line| {
            line.split_once('=')
                .map(|(k, v)| (k.to_owned(), v.to_owned()))
        })
        .collect();
    let github = asked.get("protocol").map(String::as_str) == Some("https")
        && asked.get("host").map(String::as_str) == Some("github.com");
    if !github {
        return Ok(());
    }
    let owner = asked
        .get("path")
        .and_then(|path| path.trim_start_matches('/').split('/').next())
        .map(str::to_lowercase);
    let owners = fs::read_to_string(owners_file(token_file)).unwrap_or_default();
    let own = owner.and_then(|owner| {
        (owners.lines())
            .filter_map(|line| line.split_once(' '))
            .find(|(name, _)| *name == owner)
            .map(|(_, token)| token.to_owned())
    });
    let token = own.or_else(|| fs::read_to_string(token_file).ok());
    // An empty token is a job with a name and no login.
    let Some(token) = token.filter(|token| !token.trim().is_empty()) else {
        return Ok(());
    };
    writeln!(out, "username=x-access-token\npassword={}", token.trim())
}

#[cfg(test)]
mod tests;
