//! Where a session works: one bare clone per repo, and a git worktree per session on its own
//! branch. Uses the `git` command, so the machine's own git setup (keys, credential helpers)
//! applies.
//!
//! ```text
//! repos/<name>.git   bare clone, shared by every session of that repo
//! work/<session>     the session's worktree, on branch <branch> from <base>
//! ```
//!
//! Calls block: run them with `spawn_blocking`.

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::Mutex;

use serde::Serialize;

use crate::{Error, Result};

/// The diff shown for one session stops growing past this.
pub const DIFF_CAP: usize = 2 * 1024 * 1024;
/// Shown in place of a patch that didn't fit under [`DIFF_CAP`].
pub const TOO_LARGE: &str = "(too large to show)";

// ponytail: one lock for every repo; per-repo locks if sessions start often enough to queue.
static GIT: Mutex<()> = Mutex::new(());

/// The `repos/` and `work/` folders under the machine's state folder.
pub struct Workspace {
    dir: PathBuf,
}

/// One changed file (contracts §AI Sessions, `/diff`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct FileDiff {
    /// Its path in the worktree.
    pub path: String,
    /// `added` (new files too, committed or not), `modified`, `deleted` or `renamed`.
    pub status: String,
    /// The unified diff, or [`TOO_LARGE`].
    pub patch: String,
}

/// The most files [`Workspace::files`] lists: enough for `@` mentions in a large repo.
pub const FILES_CAP: usize = 20_000;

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
        if let Some(branch) = branch {
            check_branch(branch)?;
        }
        check_branch(base)?;
        let _one_at_a_time = GIT
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let repo = self.repo(url);
        // Clone and fetch reach the network: they get Core's GitHub token, if it sent one.
        let exe = std::env::current_exe().unwrap_or_default();
        let online = crate::github::env(&self.dir, &exe);
        if repo.exists() {
            git(&repo, ["remote", "set-url", "origin", url])?;
        } else {
            let parent = repo.parent().unwrap_or(&self.dir);
            fs::create_dir_all(parent).map_err(|source| io(parent, source))?;
            run(
                parent,
                ["clone", "--bare", "--quiet", "--", url, &path_arg(&repo)],
                &[0],
                &online,
            )?;
        }
        // Remote branches land under origin/, so a fetch never touches a branch a worktree has.
        run(
            &repo,
            [
                "fetch",
                "--quiet",
                "--prune",
                "origin",
                "+refs/heads/*:refs/remotes/origin/*",
            ],
            &[0],
            &online,
        )?;
        git(&repo, ["remote", "set-head", "origin", "--auto"])?;
        let start = format!("origin/{base}");
        let found = run(
            &repo,
            [
                "rev-parse",
                "--verify",
                "--quiet",
                &format!("{start}^{{commit}}"),
            ],
            &[0, 1],
            &BTreeMap::new(),
        )?;
        if !found.status.success() {
            let said = if base == "HEAD" {
                "The repo has no default branch yet: push a first commit to it.".to_owned()
            } else {
                format!("The repo has no branch `{base}`: check the project's default branch.")
            };
            return Err(Error::Git(said));
        }
        fs::create_dir_all(self.dir.join("work")).map_err(|source| io(&self.dir, source))?;
        // Logged, so [`Workspace::branches`] can tell which branches this worktree switched to.
        git(&repo, ["config", "core.logAllRefUpdates", "true"])?;
        let path = path_arg(&work);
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
        git(&repo, ["config", &base_key(session), base])?;
        Ok(work)
    }

    /// Pushes `branch` (the one checked out, when `None`) to `origin`. On the branch checked out,
    /// what is left uncommitted is committed first with `message`; in a detached worktree,
    /// `branch` is made first. `env` holds the GitHub credential helper.
    pub fn push(
        &self,
        session: &str,
        branch: Option<&str>,
        message: &str,
        env: &BTreeMap<String, String>,
    ) -> Result<Pushed> {
        let work = self.worktree(session);
        if !work.join(".git").exists() {
            return Err(Error::Git("This AI Session has no repo to push to.".into()));
        }
        let current = current_branch(&work)?;
        let Some(branch) = branch.map(str::to_owned).or_else(|| current.clone()) else {
            return Err(Error::Git("Name a branch for these changes first.".into()));
        };
        check_branch(&branch)?;
        if current.is_none() {
            git(&work, ["switch", "--quiet", "-c", &branch])?;
        } else if !has_branch(&work, &branch)? {
            return Err(Error::Git(format!(
                "This AI Session has no branch `{branch}`."
            )));
        }
        if current.is_none() || current.as_deref() == Some(branch.as_str()) {
            git(&work, ["add", "-A"])?;
            // Exit 1: something is staged.
            let staged = run(&work, ["diff", "--cached", "--quiet"], &[0, 1], env)?;
            if staged.status.code() == Some(1) {
                run(&work, ["commit", "-q", "-m", message], &[0], env)?;
            }
        }
        let tip = format!("refs/heads/{branch}");
        let refspec = format!("{tip}:{tip}");
        run(&work, ["push", "-q", "origin", &refspec], &[0], env)?;
        let subject = text(&git(&work, ["log", "-1", "--format=%s", &tip])?)
            .trim()
            .to_owned();
        Ok(Pushed { branch, subject })
    }

    /// Renames the branch checked out to `name`, or makes `name` there when the worktree is detached.
    pub fn name_branch(&self, session: &str, name: &str) -> Result<()> {
        let work = self.worktree(session);
        if !work.join(".git").exists() {
            return Err(Error::Git("This AI Session has no repo.".into()));
        }
        check_branch(name)?;
        let current = current_branch(&work)?;
        if current.as_deref() == Some(name) {
            return Ok(());
        }
        if has_branch(&work, name)? {
            return Err(Error::Git(format!("A branch `{name}` already exists.")));
        }
        match current {
            None => git(&work, ["switch", "--quiet", "-c", name])?,
            Some(_) => git(&work, ["branch", "-m", name])?,
        };
        Ok(())
    }

    /// The branch checked out (`None` while detached) and every branch this worktree switched to
    /// that still exists, oldest first; the base branch is never one of them.
    pub fn branches(&self, session: &str) -> Result<(Option<String>, Vec<String>)> {
        let work = self.worktree(session);
        if !work.join(".git").exists() {
            return Ok((None, Vec::new()));
        }
        let current = current_branch(&work)?;
        // Exit 128: no reflog yet.
        let log = text(&run(
            &work,
            ["reflog", "show", "--format=%gs", "HEAD"],
            &[0, 128],
            &BTreeMap::new(),
        )?);
        // Exit 128: origin names no default branch.
        let base = text(&run(
            &work,
            ["rev-parse", "--abbrev-ref", "origin/HEAD"],
            &[0, 128],
            &BTreeMap::new(),
        )?);
        let mut skip = vec![
            base.trim().trim_start_matches("origin/").to_owned(),
            self.base(session)?,
        ];
        let mut names = Vec::new();
        let visited = log
            .lines()
            .rev()
            .filter_map(|line| line.strip_prefix("checkout: moving from "))
            .filter_map(|line| line.rsplit_once(" to ").map(|(_, to)| to.to_owned()));
        for name in visited.chain(current.clone()) {
            if !skip.contains(&name) && has_branch(&work, &name)? {
                skip.push(name.clone());
                names.push(name);
            }
        }
        Ok((current, names))
    }

    /// The branch the session started from, as Core named it (`HEAD` = the default branch).
    fn base(&self, session: &str) -> Result<String> {
        let work = self.worktree(session);
        // A worktree from before the base was kept per session has it under its branch.
        let keys = [
            base_key(session),
            format!(
                "branch.{}.ainkradbase",
                current_branch(&work)?.unwrap_or_default()
            ),
        ];
        for key in keys {
            // Exit 1: not set.
            let found = text(&run(
                &work,
                ["config", "--get", &key],
                &[0, 1],
                &BTreeMap::new(),
            )?);
            if !found.trim().is_empty() {
                return Ok(found.trim().to_owned());
            }
        }
        Ok("HEAD".to_owned())
    }

    /// Snapshots the session's files, committed or not, as a commit that changes nothing: its
    /// branch, index and files stay as they are. A private ref keeps it; it is never pushed.
    pub fn checkpoint(&self, session: &str) -> Result<String> {
        let work = self.worktree(session);
        if !work.join(".git").exists() {
            return Err(Error::Git("This machine has no such session.".into()));
        }
        let index = self.dir.join(format!("checkpoint-{session}.index"));
        let mut env = BTreeMap::from([
            ("GIT_INDEX_FILE".to_owned(), path_arg(&index)),
            ("GIT_AUTHOR_NAME".to_owned(), "Ainkrad".to_owned()),
            (
                "GIT_AUTHOR_EMAIL".to_owned(),
                "checkpoint@ainkrad.invalid".to_owned(),
            ),
        ]);
        env.insert("GIT_COMMITTER_NAME".into(), "Ainkrad".into());
        env.insert(
            "GIT_COMMITTER_EMAIL".into(),
            "checkpoint@ainkrad.invalid".into(),
        );
        let snapshot = (|| {
            run(&work, ["read-tree", "HEAD"], &[0], &env)?;
            run(&work, ["add", "-A"], &[0], &env)?;
            let tree = text(&run(&work, ["write-tree"], &[0], &env)?)
                .trim()
                .to_owned();
            let commit = run(
                &work,
                [
                    "commit-tree",
                    &tree,
                    "-p",
                    "HEAD",
                    "-m",
                    "Ainkrad checkpoint",
                ],
                &[0],
                &env,
            )?;
            let commit = text(&commit).trim().to_owned();
            git(
                &work,
                [
                    "update-ref",
                    &format!("refs/ainkrad/checkpoints/{commit}"),
                    &commit,
                ],
            )?;
            Ok(commit)
        })();
        let _ = fs::remove_file(&index);
        snapshot
    }

    /// Puts the session's files back as `checkpoint` holds them. Its commits stay; what differs
    /// shows as uncommitted changes, and files made since are removed (ignored ones stay).
    pub fn rewind(&self, session: &str, checkpoint: &str) -> Result<()> {
        let work = self.worktree(session);
        if !work.join(".git").exists() {
            return Err(Error::Git("This machine has no such session.".into()));
        }
        if checkpoint.len() < 40 || !checkpoint.chars().all(|c| c.is_ascii_hexdigit()) {
            return Err(Error::Git("That isn't a checkpoint.".into()));
        }
        let ours = format!("refs/ainkrad/checkpoints/{checkpoint}");
        git(&work, ["show-ref", "--verify", "--quiet", &ours])?;
        git(&work, ["read-tree", "--reset", "-u", checkpoint])?;
        git(&work, ["clean", "-fdq"])?;
        Ok(())
    }

    /// The session's files from the repo root, tracked and new, ignored ones left out; at most
    /// [`FILES_CAP`].
    pub fn files(&self, session: &str) -> Result<Vec<String>> {
        let work = self.worktree(session);
        if !work.join(".git").exists() {
            return Err(Error::Git("This machine has no such session.".into()));
        }
        let listed = git(&work, ["ls-files", "-co", "--exclude-standard"])?;
        Ok(text(&listed)
            .lines()
            .take(FILES_CAP)
            .map(str::to_owned)
            .collect())
    }

    /// Takes `patch` back in the session's worktree (`git apply -R`). git refuses paths outside
    /// the worktree, and a patch that no longer matches leaves every file as it was.
    pub fn revert(&self, session: &str, patch: &str) -> Result<()> {
        let work = self.worktree(session);
        if !work.join(".git").exists() {
            return Err(Error::Git("This machine has no such session.".into()));
        }
        let file = self.dir.join(format!("revert-{session}.patch"));
        // A patch's last line needs its newline; a trimmed one is "corrupt" to git.
        let patch = format!("{}\n", patch.trim_end_matches('\n'));
        fs::write(&file, patch).map_err(|source| io(&file, source))?;
        let applied = git(
            &work,
            ["apply", "-R", "--whitespace=nowarn", &path_arg(&file)],
        );
        let _ = fs::remove_file(&file);
        applied.map(|_| ())
    }

    /// What the session changed since it branched from `base`: commits, uncommitted edits and
    /// new files. Patches add up to at most [`DIFF_CAP`]; the list stays whole.
    pub fn diff(&self, session: &str) -> Result<Vec<FileDiff>> {
        let work = self.worktree(session);
        if !work.exists() {
            return Err(Error::Git("This machine has no such session.".into()));
        }
        if !work.join(".git").exists() {
            return Ok(Vec::new());
        }
        let base = self.base(session)?;
        check_branch(&base)?;
        let from = text(&git(
            &work,
            ["merge-base", "HEAD", &format!("origin/{base}")],
        )?)
        .trim()
        .to_owned();
        let mut files = Vec::new();
        let listed = git(&work, ["diff", "--name-status", "-z", "-M", &from])?;
        let mut fields = listed
            .stdout
            .split(|byte| *byte == 0)
            .map(|field| String::from_utf8_lossy(field).into_owned());
        while let Some(code) = fields.next().filter(|code| !code.is_empty()) {
            let renamed = code.starts_with('R');
            let path = if renamed {
                fields.next();
                fields.next()
            } else {
                fields.next()
            };
            let Some(path) = path else { break };
            let status = match code.chars().next() {
                Some('A') => "added",
                Some('D') => "deleted",
                Some('R') => "renamed",
                _ => "modified",
            };
            let patch = text(&git(&work, ["diff", "-M", &from, "--", &path])?);
            files.push(FileDiff {
                path,
                status: status.into(),
                patch,
            });
        }
        let untracked = git(&work, ["ls-files", "--others", "--exclude-standard", "-z"])?;
        for path in untracked
            .stdout
            .split(|byte| *byte == 0)
            .filter(|path| !path.is_empty())
        {
            let path = String::from_utf8_lossy(path).into_owned();
            // `--no-index` exits 1 when the files differ, which they always do here.
            let patch = text(&run(
                &work,
                ["diff", "--no-index", "--", "/dev/null", &path],
                &[0, 1],
                &BTreeMap::new(),
            )?);
            files.push(FileDiff {
                path,
                status: "added".into(),
                patch,
            });
        }
        // Patches that fit are kept in order; one that doesn't is dropped, smaller ones after it
        // may still fit.
        let mut used = 0;
        for file in &mut files {
            if used + file.patch.len() > DIFF_CAP {
                file.patch = TOO_LARGE.into();
            } else {
                used += file.patch.len();
            }
        }
        Ok(files)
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

/// A branch name git accepts that can't be read as an option.
/// What [`Workspace::push`] pushed: the branch and its last commit's subject.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pushed {
    /// The branch.
    pub branch: String,
    /// The subject of its last commit.
    pub subject: String,
}

/// The repo config key that keeps a session's base.
fn base_key(session: &str) -> String {
    format!("ainkrad.{session}.base")
}

fn current_branch(work: &Path) -> Result<Option<String>> {
    let name = text(&git(work, ["branch", "--show-current"])?)
        .trim()
        .to_owned();
    Ok((!name.is_empty()).then_some(name))
}

fn has_branch(work: &Path, name: &str) -> Result<bool> {
    let tip = format!("refs/heads/{name}");
    // Exit 1: no such branch.
    let found = run(
        work,
        ["show-ref", "--verify", "--quiet", &tip],
        &[0, 1],
        &BTreeMap::new(),
    )?;
    Ok(found.status.success())
}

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
        Err(Error::Git(format!(
            "`{name}` isn't a branch name git accepts"
        )))
    }
}

fn git<const N: usize>(dir: &Path, args: [&str; N]) -> Result<Output> {
    run(dir, args, &[0], &BTreeMap::new())
}

fn run<const N: usize>(
    dir: &Path,
    args: [&str; N],
    ok: &[i32],
    env: &BTreeMap<String, String>,
) -> Result<Output> {
    let mut command = Command::new("git");
    command
        .current_dir(dir)
        .args(args)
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
        args.first().copied().unwrap_or_default()
    )))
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
