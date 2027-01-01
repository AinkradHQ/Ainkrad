//! Where a session works: one bare clone per repo, and a git worktree per session and repo.
//! Uses the `git` command. github.com gets Core's token for the job (`github`), never the
//! machine's own login; other hosts keep the machine's own git setup (keys, credential helpers).
//!
//! ```text
//! repos/<name>.git         bare clone, shared by every session of that repo
//! work/<session>           a single-repo session's worktree, on branch <branch> from <base>
//! work/<session>/<repo>/   a session across repos: one worktree per repo, side by side
//! ```
//!
//! Calls block: run them with `spawn_blocking`.

use std::collections::{BTreeMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::time::Duration;

use ainkrad_protocol::link::{SessionStart, StartRepo};
use serde::Serialize;

use crate::{Error, Result};

mod branches;
mod checkpoint;
mod clean;
mod diff;
mod project;
mod trees;
pub use branches::Pushed;
pub use clean::Cleaned;
pub(crate) use clean::for_core as clean_for_core;
use trees::{Tree, base_key};

/// The diff shown for one session stops growing past this.
pub const DIFF_CAP: usize = 2 * 1024 * 1024;
/// Shown in place of a patch that didn't fit under [`DIFF_CAP`].
pub const TOO_LARGE: &str = "(too large to show)";

/// A clone's branches of its origin, kept under `origin/`.
const REMOTE_BRANCHES: &str = "+refs/heads/*:refs/remotes/origin/*";

/// The `repos/` and `work/` folders under the machine's state folder.
pub struct Workspace {
    dir: PathBuf,
}

/// One changed file (contracts §AI Sessions, `/diff`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct FileDiff {
    /// The repo it is in, for a session across repos.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub repo: Option<String>,
    /// Its path in its repo's worktree.
    pub path: String,
    /// `added` (new files too, committed or not), `modified`, `deleted` or `renamed`.
    pub status: String,
    /// The unified diff, or [`TOO_LARGE`].
    pub patch: String,
}

/// The most files [`Workspace::files`] lists: enough for `@` mentions in a large repo.
pub(crate) const FILES_CAP: usize = 20_000;

impl Workspace {
    /// The workspace in the machine's state folder.
    pub fn at(dir: impl Into<PathBuf>) -> Self {
        Self { dir: dir.into() }
    }

    /// The session's worktree.
    pub fn worktree(&self, session: &str) -> PathBuf {
        self.dir.join("work").join(session)
    }

    /// Makes the session's worktree: clones the repo (or fetches it, if cloned before) and adds
    /// a worktree at `base` (`HEAD` = the repo's default branch): on a new `branch` when one is
    /// given, else detached, for the agent to make its own branches. Without a repo, an empty
    /// folder. If the worktree is already there (a start sent twice, a restart), it is kept as it is.
    pub fn prepare(
        &self,
        session: &str,
        repo_url: Option<&str>,
        branch: Option<&str>,
        base: &str,
    ) -> Result<PathBuf> {
        let work = self.worktree(session);
        if work.exists() {
            return Ok(work);
        }
        let Some(url) = repo_url else {
            fs::create_dir_all(&work).map_err(|source| io(&work, source))?;
            return Ok(work);
        };
        let _one_at_a_time = lock(&self.dir)?;
        self.add_tree(url, branch, base, &work, &base_key(session, None), session)?;
        Ok(work)
    }

    /// Makes the session's folder for `start`: [`Workspace::prepare`] for one repo or none, and
    /// for more, a worktree per repo side by side, each detached at its own base.
    pub fn prepare_start(&self, start: &SessionStart) -> Result<PathBuf> {
        let (id, base) = (start.session_id.as_str(), start.base.as_str());
        match start.repos.as_slice() {
            [] => self.prepare(id, start.repo_url.as_deref(), start.branch.as_deref(), base),
            [one] => {
                let base = one.base.as_deref().unwrap_or(base);
                self.prepare(id, Some(&one.url), start.branch.as_deref(), base)
            }
            many => self.prepare_repos(id, many, base),
        }
    }

    fn prepare_repos(&self, session: &str, repos: &[StartRepo], base: &str) -> Result<PathBuf> {
        let work = self.worktree(session);
        if work.exists() {
            return Ok(work);
        }
        let mut seen = HashSet::new();
        for repo in repos {
            check_repo_name(&repo.name)?;
            if !seen.insert(repo.name.as_str()) {
                return Err(Error::BadRepoName(repo.name.clone()));
            }
        }
        let _one_at_a_time = lock(&self.dir)?;
        fs::create_dir_all(&work).map_err(|source| io(&work, source))?;
        for repo in repos {
            let base = repo.base.as_deref().unwrap_or(base);
            let key = base_key(session, Some(&repo.name));
            let path = work.join(&repo.name);
            if let Err(error) = self.add_tree(&repo.url, None, base, &path, &key, session) {
                // Half a session is none: the folder goes, so a retry starts over.
                let _ = fs::remove_dir_all(&work);
                for repo in repos {
                    let _ = git(&self.repo(&repo.url), ["worktree", "prune"]);
                }
                return Err(error);
            }
        }
        Ok(work)
    }

    /// Clones `url` (or fetches it, if cloned before) with `session`'s GitHub token and adds a
    /// worktree for it at `path`, from `base`: on a new `branch` when one is given, else
    /// detached. Keeps the base under `key`. The caller holds the git lock.
    fn add_tree(
        &self,
        url: &str,
        branch: Option<&str>,
        base: &str,
        path: &Path,
        key: &str,
        session: &str,
    ) -> Result<()> {
        if let Some(branch) = branch {
            check_branch(branch)?;
        }
        check_branch(base)?;
        let repo = self.repo(url);
        if repo.exists() {
            git(&repo, ["remote", "set-url", "origin", url])?;
        } else {
            let parent = repo.parent().unwrap_or(&self.dir);
            fs::create_dir_all(parent).map_err(|source| io(parent, source))?;
            run(
                parent,
                ["clone", "--bare", "--quiet", "--", url, &path_arg(&repo)],
                &[0],
                &self.online(Some(session)),
            )?;
        }
        self.refresh(&repo, &self.online(Some(session)))?;
        require_base(&repo, url, base)?;
        let start = format!("origin/{base}");
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|source| io(parent, source))?;
        }
        // Logged, so [`Workspace::branches`] can tell which branches this worktree switched to.
        git(&repo, ["config", "core.logAllRefUpdates", "true"])?;
        let path = path_arg(path);
        match branch {
            Some(branch) => git(
                &repo,
                [
                    "worktree",
                    "add",
                    "--quiet",
                    "--no-track",
                    "-b",
                    branch,
                    &path,
                    &start,
                ],
            )?,
            None => git(
                &repo,
                ["worktree", "add", "--quiet", "--detach", &path, &start],
            )?,
        };
        // Kept with the repo, so the diff knows the base for as long as the worktree lives.
        git(&repo, ["config", key, base])?;
        Ok(())
    }

    /// [`Workspace::fetch`], then points `origin/HEAD` at the remote's default branch. A repo nobody
    /// pushed to has none: git then exits 1, and [`require_base`] says it in words.
    fn refresh(&self, repo: &Path, online: &BTreeMap<String, String>) -> Result<()> {
        self.fetch(repo, online)?;
        // `set-head --auto` asks GitHub too: it needs the token as much as the fetch does.
        let args = ["remote", "set-head", "origin", "--auto"];
        run(repo, args, &[0, 1], online).map(drop)
    }

    /// Brings a clone's `origin/*` up to date. Remote branches land there, so a fetch never touches
    /// a branch a worktree has. The caller holds the git lock.
    fn fetch(&self, repo: &Path, online: &BTreeMap<String, String>) -> Result<()> {
        let args = ["fetch", "--quiet", "--prune", "origin", REMOTE_BRANCHES];
        run(repo, args, &[0], online).map(drop)
    }

    /// What git needs to reach the network: the GitHub tokens Core sent for `job` (a session's or
    /// a terminal's id, or `clean`), or none (github.com then gets nothing).
    fn online(&self, job: Option<&str>) -> BTreeMap<String, String> {
        let exe = std::env::current_exe().unwrap_or_default();
        let folder = job.map(|job| crate::github::folder(&self.dir, job));
        crate::github::env(folder.as_deref(), &exe)
    }

    /// [`Workspace::online`], giving up on a transfer that moves no data for `stall`, so a dead
    /// server can't hold the git lock (and with it every AI Session start on this machine).
    fn online_until(&self, job: Option<&str>, stall: Duration) -> BTreeMap<String, String> {
        let mut online = self.online(job);
        let seconds = stall.as_secs().max(1).to_string();
        online.insert("GIT_HTTP_LOW_SPEED_LIMIT".into(), "1".into());
        online.insert("GIT_HTTP_LOW_SPEED_TIME".into(), seconds);
        online
    }

    /// The session's files from its folder, tracked and new, ignored ones left out; at most
    /// [`FILES_CAP`]. Across repos, each path starts with its repo's folder (`web/src/a.rs`).
    pub fn files(&self, session: &str) -> Result<Vec<String>> {
        let trees = self.trees(session)?;
        if trees.is_empty() {
            return Err(Error::NoRepo);
        }
        let mut files = Vec::new();
        for tree in trees {
            let listed = git(&tree.path, ["ls-files", "-co", "--exclude-standard"])?;
            let folder = tree.name.map(|name| format!("{name}/")).unwrap_or_default();
            let room = FILES_CAP.saturating_sub(files.len());
            files.extend(
                text(&listed)
                    .lines()
                    .take(room)
                    .map(|f| format!("{folder}{f}")),
            );
        }
        Ok(files)
    }

    /// Takes `patch` back in the worktree of `repo` (`git apply -R`). git refuses paths outside
    /// the worktree, and a patch that no longer matches leaves every file as it was.
    pub fn revert(&self, session: &str, repo: Option<&str>, patch: &str) -> Result<()> {
        let work = self.tree(session, repo)?.path;
        let file = self.dir.join(format!("revert-{session}.patch"));
        // A patch's last line needs its newline; a trimmed one is "corrupt" to git.
        let patch = format!("{}\n", patch.trim_end_matches('\n'));
        fs::write(&file, patch).map_err(|source| io(&file, source))?;
        let applied = git(
            &work,
            ["apply", "-R", "--whitespace=nowarn", &path_arg(&file)],
        );
        let _ = fs::remove_file(&file);
        match applied {
            Err(Error::Git(said)) => Err(Error::PatchMismatch(said)),
            done => done.map(|_| ()),
        }
    }

    /// `repos/<name>.git`, the name read from the URL so the folder says which repo it is.
    fn repo(&self, url: &str) -> PathBuf {
        let name: String = url
            .trim_end_matches('/')
            .trim_end_matches(".git")
            .split("://")
            .last()
            .unwrap_or(url)
            .chars()
            .map(|c| {
                if c.is_ascii_alphanumeric() || c == '.' {
                    c
                } else {
                    '-'
                }
            })
            .collect();
        let name = name.trim_matches(|c| c == '-' || c == '.');
        self.dir.join("repos").join(format!(
            "{}.git",
            if name.is_empty() { "repo" } else { name }
        ))
    }
}

/// The git lock, held across a clone and its worktree until it is dropped. A file, because
/// `ainkrad machine clean` fetches beside the running service.
// ponytail: one lock for every repo; per-repo locks if sessions start often enough to queue.
fn lock(dir: &Path) -> Result<fs::File> {
    let path = dir.join("git.lock");
    fs::create_dir_all(dir)
        .and_then(|()| fs::File::create(&path))
        .and_then(|file| file.lock().map(|()| file))
        .map_err(|source| io(&path, source))
}

/// A repo name that is a plain folder name, so a session's worktrees stay inside its folder.
fn check_repo_name(name: &str) -> Result<()> {
    let plain = name
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || "-_.".contains(c));
    if plain && !name.is_empty() && !name.starts_with('.') {
        Ok(())
    } else {
        Err(Error::BadRepoName(name.to_owned()))
    }
}

/// A branch name git accepts that can't be read as an option.
fn check_branch(name: &str) -> Result<()> {
    let ok = name == "HEAD"
        || (!name.starts_with('-')
            && Command::new("git")
                .args(["check-ref-format", "--branch", name])
                .output()
                .is_ok_and(|out| out.status.success()));
    if ok {
        Ok(())
    } else {
        Err(Error::BadBranchName(name.to_owned()))
    }
}

/// Fails, in words, unless work can start from `origin/<base>` (`HEAD`: the default branch). A
/// repo nobody pushed to has no branch at all, whatever name its project keeps for one: the
/// error names it (`owner/name`, from `url`), since a project has several.
fn require_base(repo: &Path, url: &str, base: &str) -> Result<()> {
    let start = format!("origin/{base}^{{commit}}");
    let args = ["rev-parse", "--verify", "--quiet", &start];
    if run(repo, args, &[0, 1], &BTreeMap::new())?.status.success() {
        return Ok(());
    }
    let pushed = git(repo, ["for-each-ref", "--count=1", "refs/remotes/origin"])?;
    Err(Error::Git(if base == "HEAD" || pushed.stdout.is_empty() {
        let path = url.trim_end_matches('/').trim_end_matches(".git");
        let name: Vec<&str> = path.rsplit('/').take(2).collect();
        format!(
            "{} has no commits yet. Create its first commit, then try again.",
            name.into_iter().rev().collect::<Vec<_>>().join("/")
        )
    } else {
        format!("The repo has no branch `{base}`: check the project's default branch.")
    }))
}

fn git<const N: usize>(dir: &Path, args: [&str; N]) -> Result<Output> {
    run(dir, args, &[0], &BTreeMap::new())
}

fn run<'a>(
    dir: &Path,
    args: impl IntoIterator<Item = &'a str> + Clone,
    ok: &[i32],
    env: &BTreeMap<String, String>,
) -> Result<Output> {
    let mut command = Command::new("git");
    command
        .current_dir(dir)
        .args(args.clone())
        .envs(env)
        .env("GIT_TERMINAL_PROMPT", "0");
    // Never wait on a password prompt nobody will see.
    if std::env::var_os("GIT_SSH_COMMAND").is_none() {
        command.env("GIT_SSH_COMMAND", "ssh -o BatchMode=yes");
    }
    let output = command.output().map_err(|source| io(dir, source))?;
    if output.status.code().is_some_and(|code| ok.contains(&code)) {
        return Ok(output);
    }
    let said = String::from_utf8_lossy(&output.stderr);
    let said = said.trim().lines().last().unwrap_or("it failed");
    Err(Error::Git(format!(
        "git {} failed: {said}",
        subcommand(args)
    )))
}

/// The git subcommand in `args`, past options and the value of each `-c`.
fn subcommand<'a>(args: impl IntoIterator<Item = &'a str>) -> &'a str {
    let mut args = args.into_iter();
    while let Some(arg) = args.next() {
        if arg == "-c" {
            args.next();
        } else if !arg.starts_with('-') {
            return arg;
        }
    }
    ""
}

fn text(output: &Output) -> String {
    String::from_utf8_lossy(&output.stdout).into_owned()
}

fn path_arg(path: &Path) -> String {
    path.to_string_lossy().into_owned()
}

fn io(path: &Path, source: std::io::Error) -> Error {
    Error::Io {
        path: path.to_owned(),
        source,
    }
}

#[cfg(test)]
mod tests {
    use super::subcommand;

    #[test]
    fn the_failed_command_is_named_past_config_options() {
        assert_eq!(subcommand(["status", "--porcelain"]), "status");
        assert_eq!(
            subcommand(["-c", "core.fsmonitor=false", "-c", "a=b", "status", "-z"]),
            "status"
        );
        assert_eq!(subcommand(["--no-pager", "-c", "x=y", "log"]), "log");
        assert_eq!(subcommand(["-c", "x=y"]), "");
    }
}
