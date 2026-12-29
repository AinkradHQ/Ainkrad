//! A project terminal's checkout: a worktree of the project's repo on its branch (not detached),
//! fetched and fast-forwarded each time a terminal opens there, so it never sits days behind.
//! Clone and fetch give up when the transfer stalls, so a dead server can't hold the git lock
//! (and with it every AI Session start on this machine) for long.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::time::Duration;

use super::{
    REMOTE_BRANCHES, Workspace, check_branch, git, io, lock, no_base, path_arg, require_base, run,
};
use crate::Result;

impl Workspace {
    /// The checkout at `work/<key>` of `url`, on `base` (`HEAD`: the repo's default branch),
    /// made on first use, with the GitHub token Core sent for the terminal `job`. Each call
    /// fetches, and fast-forwards the checkout when it is clean and behind; local work is left
    /// as it is. A transfer that moves no data for `stall` fails.
    pub fn prepare_project(
        &self,
        key: &str,
        url: &str,
        base: &str,
        job: &str,
        stall: Duration,
    ) -> Result<PathBuf> {
        check_branch(base)?;
        let work = self.worktree(key);
        let repo = self.repo(url);
        let online = self.online_until(Some(job), stall);
        let _one_at_a_time = lock(&self.dir)?;
        if repo.exists() {
            git(&repo, ["remote", "set-url", "origin", url])?;
        } else {
            let parent = repo.parent().unwrap_or(&self.dir);
            std::fs::create_dir_all(parent).map_err(|source| io(parent, source))?;
            let target = path_arg(&repo);
            run(
                parent,
                ["clone", "--bare", "--quiet", "--", url, &target],
                &[0],
                &online,
            )?;
        }
        self.fetch(&repo, &online)?;
        // `set-head --auto` asks GitHub too: it needs the token as much as the fetch does.
        run(
            &repo,
            ["remote", "set-head", "origin", "--auto"],
            // 1: an empty repo has no head to find; the check below says so.
            &[0, 1],
            &online,
        )?;
        let branch = if base == "HEAD" {
            let head = run(
                &repo,
                ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"],
                &[0, 128],
                &BTreeMap::new(),
            )?;
            if !head.status.success() {
                return Err(no_base(base));
            }
            let head = String::from_utf8_lossy(&head.stdout).trim().to_owned();
            head.strip_prefix("origin/").unwrap_or(&head).to_owned()
        } else {
            base.to_owned()
        };
        let upstream = format!("origin/{branch}");
        require_base(&repo, &branch)?;
        if work.exists() {
            // Clean and behind: catch up. Anything else (local commits, edits) stays.
            let clean = git(&work, ["status", "--porcelain"]).is_ok_and(|o| o.stdout.is_empty());
            if clean {
                let _ = git(&work, ["merge", "--ff-only", "--quiet", &upstream]);
            }
            return Ok(work);
        }
        if let Some(parent) = work.parent() {
            std::fs::create_dir_all(parent).map_err(|source| io(parent, source))?;
        }
        let path = path_arg(&work);
        // On the branch itself, brought up to date; where another worktree has it checked out
        // already, detached at its newest commit instead.
        let on_branch = git(&repo, ["branch", "-f", &branch, &upstream])
            .and_then(|_| git(&repo, ["worktree", "add", "--quiet", &path, &branch]));
        if on_branch.is_ok() {
            // So `git pull` and `git status` in the terminal know where it came from: a bare
            // clone has no fetch refspec, and an upstream needs one.
            if git(&repo, ["config", "--get", "remote.origin.fetch"]).is_err() {
                let _ = git(&repo, ["config", "remote.origin.fetch", REMOTE_BRANCHES]);
            }
            let _ = git(&repo, ["branch", "--set-upstream-to", &upstream, &branch]);
        } else {
            git(
                &repo,
                ["worktree", "add", "--quiet", "--detach", &path, &upstream],
            )?;
        }
        Ok(work)
    }
}
