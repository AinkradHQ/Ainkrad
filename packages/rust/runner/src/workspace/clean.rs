//! Removing the workspaces of ended sessions (`ainkrad machine clean`, and once a day when Core
//! asks, with its GitHub tokens).
//!
//! The one rule: a workspace with work that is only here stays. "Only here" is anything git can
//! see that its origin doesn't have: uncommitted or new files, stashes, commits on a branch, on a
//! detached head or left behind by a switch, a half-done rebase, and the same in any repo inside
//! it. Whatever can't be checked (origin unreachable, a damaged repo) stays too. Files the repo
//! ignores (build output, `.env`) aren't work and go with the workspace.
//!
//! Nothing here deletes a folder with files in it by itself: `git worktree remove` (never
//! `--force`, so git checks again) and `rmdir` do, and both refuse one that changed meanwhile.

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::GitHub;
use serde::Serialize;

use super::{Tree, Workspace, git, io, lock, path_arg, run, text};
use crate::Result;

/// The daily clean leaves a workspace alone until nothing touched it for this long, so an ended
/// session's changes can still be read in the app for a while.
const QUIET: Duration = Duration::from_secs(7 * 24 * 3600);

/// An ended session's workspace, and what became of it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Cleaned {
    /// The session.
    pub session: String,
    /// Its folder.
    pub path: PathBuf,
    /// Why it stays; `None` when it was removed (in a dry run: would be).
    pub kept: Option<String>,
}

/// The GitHub folder of Core's daily clean, a job of its own.
const JOB: &str = "clean";

/// Core's daily clean: with its GitHub tokens, held only while it runs, so a private repo's
/// origin can be checked too.
pub(crate) async fn for_core(dir: PathBuf, github: Option<GitHub>) {
    // Without them (unwritable) it still cleans: a private repo's folder is then kept.
    let _held = crate::github::hold(&dir, JOB, github.as_ref()).inspect_err(
        |error| tracing::warn!(%error, "couldn't keep the GitHub token for the clean"),
    );
    let workspace = Workspace::at(&dir);
    let cleaned =
        tokio::task::spawn_blocking(move || workspace.clean(QUIET, false, Some(JOB))).await;
    match cleaned {
        Ok(Ok(cleaned)) => {
            for one in cleaned {
                match one.kept {
                    None => tracing::info!(session = one.session, "removed its workspace"),
                    Some(why) => {
                        tracing::info!(session = one.session, why, "kept its workspace");
                    }
                }
            }
        }
        Ok(Err(error)) => tracing::warn!(%error, "couldn't clean the workspaces"),
        Err(error) => tracing::warn!(%error, "cleaning the workspaces stopped"),
    }
}

impl Workspace {
    /// Removes the workspace of every ended session untouched for `quiet` whose work is all on its
    /// origin, or that has none; with `dry_run`, only says which. A session is ended when the
    /// machine keeps nothing to pick it up with (`sessions/<id>`).
    /// GitHub is reached with the tokens of `job`'s folder, if any.
    pub fn clean(&self, quiet: Duration, dry_run: bool, job: Option<&str>) -> Result<Vec<Cleaned>> {
        let work = self.dir.join("work");
        let entries = match fs::read_dir(&work) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
            other => other.map_err(|source| io(&work, source))?,
        };
        let mut sessions: Vec<String> = entries
            .flatten()
            .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
            .filter_map(|entry| entry.file_name().into_string().ok())
            .filter(|name| SessionId::parse(name).is_some() && self.ended(name))
            .collect();
        sessions.sort();
        // One fetch per repo, however many sessions it had.
        let mut fetched = HashMap::new();
        let mut cleaned = Vec::new();
        for session in sessions {
            let path = self.worktree(&session);
            if !quiet.is_zero() && touched(&path).is_none_or(|age| age < quiet) {
                continue;
            }
            let kept = self
                .clean_one(&session, dry_run, job, &mut fetched)
                .unwrap_or_else(|error| Some(format!("it couldn't be checked: {error}")));
            cleaned.push(Cleaned {
                session,
                path,
                kept,
            });
        }
        Ok(cleaned)
    }

    fn ended(&self, session: &str) -> bool {
        // Anything but a plain "not there" (no permission, say) counts as still running.
        matches!(
            self.dir.join("sessions").join(session).try_exists(),
            Ok(false)
        )
    }

    /// Removes one session's workspace, or says why it stays.
    fn clean_one(
        &self,
        session: &str,
        dry_run: bool,
        job: Option<&str>,
        fetched: &mut HashMap<PathBuf, Result<(), String>>,
    ) -> Result<Option<String>> {
        let work = self.worktree(session);
        let trees = self.trees(session)?;
        let single = matches!(trees.as_slice(), [Tree { name: None, .. }]);
        if !single && let Some(stray) = outside(&work, &trees)? {
            return Ok(Some(format!("`{stray}` is in none of its repos")));
        }
        for tree in &trees {
            let named = |why| match &tree.name {
                Some(name) => format!("{name}: {why}"),
                None => why,
            };
            if let Some(why) = only_here(&tree.path)? {
                return Ok(Some(named(why)));
            }
            for nested in repos_inside(&tree.path)? {
                let inside = path_arg(nested.strip_prefix(&tree.path).unwrap_or(&nested));
                let known = ["--remotes", "--tags"];
                let why = match only_here(&nested)? {
                    None => unpushed(&nested, &["--branches".to_owned()], &known)?,
                    found => found,
                };
                if let Some(why) = why {
                    return Ok(Some(named(format!("the repo in `{inside}`: {why}"))));
                }
            }
            if let Err(why) = self.fetch_once(&tree.path, job, fetched)? {
                return Ok(Some(named(format!(
                    "its origin can't be reached to check what was pushed: {why}"
                ))));
            }
            let (_, branches) = self.tree_branches(session, tree)?;
            let branches: Vec<String> =
                (branches.iter().map(|name| format!("refs/heads/{name}"))).collect();
            if let Some(why) = unpushed(&tree.path, &branches, &["--remotes=origin"])? {
                return Ok(Some(named(why)));
            }
        }
        if dry_run {
            return Ok(None);
        }
        let _one_at_a_time = lock(&self.dir)?;
        // The session may have started while this waited for the lock.
        if !self.ended(session) {
            return Ok(Some("it started again".to_owned()));
        }
        for tree in &trees {
            // From the shared clone: git won't remove the worktree it runs in on every system.
            let clone = common_dir(&tree.path)?;
            git(&clone, ["worktree", "remove", &path_arg(&tree.path)])?;
        }
        if !single {
            // Refuses a folder with anything in it.
            fs::remove_dir(&work).map_err(|source| io(&work, source))?;
        }
        Ok(None)
    }

    /// Brings `origin/*` up to date in the clone of `tree`, once per clean. The inner error is
    /// why it couldn't.
    fn fetch_once(
        &self,
        tree: &Path,
        job: Option<&str>,
        fetched: &mut HashMap<PathBuf, Result<(), String>>,
    ) -> Result<Result<(), String>> {
        let clone = common_dir(tree)?;
        if let Some(done) = fetched.get(&clone) {
            return Ok(done.clone());
        }
        let _one_at_a_time = lock(&self.dir)?;
        // Without a job's token (`ainkrad machine clean`) a private repo's fetch fails, and its
        // folder is kept.
        let online = self.online_until(job, Duration::from_secs(30));
        let done = self
            .fetch(&clone, &online)
            .map_err(|error| error.to_string());
        fetched.insert(clone, done.clone());
        Ok(done)
    }
}

/// How long ago a session's folder last changed: the folder, its worktrees, and what git writes
/// for each. `None` when that can't be read.
fn touched(work: &Path) -> Option<Duration> {
    let mut paths = vec![work.to_owned()];
    let mut trees = vec![work.to_owned()];
    trees.extend(fs::read_dir(work).ok()?.flatten().map(|entry| entry.path()));
    for tree in trees.iter().filter(|tree| tree.join(".git").exists()) {
        paths.push(tree.clone());
        paths.extend(git_paths(tree, ["HEAD", "index", "logs/HEAD"]).ok()?);
    }
    let newest = (paths.iter())
        .filter_map(|path| fs::metadata(path).and_then(|meta| meta.modified()).ok())
        .max()?;
    Some(SystemTime::now().duration_since(newest).unwrap_or_default())
}

/// Something in the session's folder that is none of its worktrees.
fn outside(work: &Path, trees: &[Tree]) -> Result<Option<String>> {
    let entries = fs::read_dir(work).map_err(|source| io(work, source))?;
    for entry in entries {
        let path = entry.map_err(|source| io(work, source))?.path();
        if !trees.iter().any(|tree| tree.path == path) {
            return Ok(path.file_name().map(|n| n.to_string_lossy().into_owned()));
        }
    }
    Ok(None)
}

/// Work in the repo at `path` that no commit holds yet.
fn only_here(path: &Path) -> Result<Option<String>> {
    // Read-only, and never from a cache that could miss a change.
    let env = BTreeMap::from([("GIT_OPTIONAL_LOCKS".to_owned(), "0".to_owned())]);
    let status = [
        "-c",
        "core.fsmonitor=false",
        "-c",
        "core.untrackedCache=false",
        "status",
        "--porcelain",
        "--untracked-files=all",
        "--ignore-submodules=none",
    ];
    let changed = text(&run(path, status, &[0], &env)?).lines().count();
    if changed > 0 {
        let files = if changed == 1 { "file" } else { "files" };
        return Ok(Some(format!("{changed} uncommitted {files}")));
    }
    // `assume-unchanged` (lower case) and `skip-worktree` (S) hide a file's changes from status.
    let hidden = text(&git(path, ["ls-files", "-v"])?)
        .lines()
        .any(|line| line.starts_with(|flag: char| flag.is_ascii_lowercase() || flag == 'S'));
    if hidden {
        return Ok(Some("git was told not to look at some of its files".into()));
    }
    let half_done = [
        "rebase-merge",
        "rebase-apply",
        "MERGE_HEAD",
        "CHERRY_PICK_HEAD",
        "REVERT_HEAD",
        "BISECT_LOG",
    ];
    if git_paths(path, half_done)?.iter().any(|path| path.exists()) {
        return Ok(Some("a rebase, merge or bisect is half done".into()));
    }
    // Shared by every worktree of the clone, so this can be another session's: it stays anyway.
    if !git(path, ["stash", "list"])?.stdout.is_empty() {
        return Ok(Some("its repo has stashed changes".into()));
    }
    Ok(None)
}

/// Commits of `HEAD`, `branches` and heads a switch left behind that `known` refs don't have.
fn unpushed(path: &Path, branches: &[String], known: &[&str]) -> Result<Option<String>> {
    let mut args = vec!["rev-list", "--count", "HEAD"];
    args.extend(branches.iter().map(String::as_str));
    let left = left_behind(path)?;
    args.extend(left.iter().map(String::as_str));
    args.push("--not");
    args.extend(known);
    let count = text(&run(path, args, &[0], &BTreeMap::new())?);
    Ok(match count.trim() {
        "0" => None,
        "1" => Some("1 commit that isn't pushed".into()),
        count => Some(format!("{count} commits that aren't pushed")),
    })
}

/// The commits `HEAD` was on when it switched away. On a branch the branch still has them; made on
/// a detached head, only this worktree's reflog does, and it goes with the worktree.
fn left_behind(path: &Path) -> Result<Vec<String>> {
    // Exit 128: no reflog yet.
    let args = ["reflog", "show", "--format=%H %gs", "HEAD"];
    let log = text(&run(path, args, &[0, 128], &BTreeMap::new())?);
    let lines: Vec<&str> = log.lines().collect();
    Ok(lines
        .windows(2)
        .filter(|pair| pair[0].contains(" checkout: moving from "))
        .filter_map(|pair| pair[1].split(' ').next())
        .map(str::to_owned)
        .collect())
}

/// The repos inside `tree` (clones, submodules, a package manager's checkouts), ignored folders
/// included.
fn repos_inside(tree: &Path) -> Result<Vec<PathBuf>> {
    let mut found = Vec::new();
    let mut folders = vec![tree.to_owned()];
    while let Some(folder) = folders.pop() {
        for entry in fs::read_dir(&folder).map_err(|source| io(&folder, source))? {
            let entry = entry.map_err(|source| io(&folder, source))?;
            if entry.file_name() == ".git" {
                if folder != tree {
                    found.push(folder.clone());
                }
            } else if entry.file_type().is_ok_and(|kind| kind.is_dir()) {
                folders.push(entry.path());
            }
        }
    }
    Ok(found)
}

/// Where git keeps `names` for the worktree at `path`.
fn git_paths<const N: usize>(path: &Path, names: [&str; N]) -> Result<Vec<PathBuf>> {
    let args = std::iter::once("rev-parse").chain(names.iter().flat_map(|n| ["--git-path", n]));
    let listed = text(&run(path, args, &[0], &BTreeMap::new())?);
    Ok(listed.lines().map(|line| path.join(line)).collect())
}

/// The clone the worktree at `path` belongs to.
fn common_dir(path: &Path) -> Result<PathBuf> {
    let args = ["rev-parse", "--path-format=absolute", "--git-common-dir"];
    Ok(PathBuf::from(text(&git(path, args)?).trim()))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Core's tokens are held only while its clean runs.
    #[tokio::test]
    async fn the_cleans_github_token_goes_with_it() {
        let dir = tempfile::tempdir().unwrap();
        let github = GitHub {
            token: "gho_made_up".into(),
            ..GitHub::default()
        };
        for_core(dir.path().to_owned(), Some(github)).await;
        assert!(!crate::github::folder(dir.path(), JOB).exists());
    }
}
