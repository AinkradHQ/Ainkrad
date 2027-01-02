//! A project and its repos (`/api/projects`).

use jiff::Timestamp;
use serde::{Deserialize, Serialize};

use crate::ids::{ProjectId, ProjectRepoId};

/// A project: its repos and the sessions run on them.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Project {
    /// Its id.
    pub id: ProjectId,
    /// Shown everywhere.
    pub name: String,
    /// Deprecated: the first repo's URL, if any; use `repos`.
    #[serde(default)]
    pub repo_url: Option<String>,
    /// Deprecated: the first repo's branch; use `repos`.
    #[serde(default)]
    pub default_branch: Option<String>,
    /// When it was created.
    pub created_at: Timestamp,
    /// When it last changed.
    pub updated_at: Timestamp,
    /// Its repos, in order. Empty in events stored before projects held several.
    #[serde(default)]
    pub repos: Vec<ProjectRepo>,
    /// The tools ([`super::tools::TOOLS`]) its AI Sessions need: the person's own list when
    /// `needs_own`, else what its repos say.
    #[serde(default)]
    pub needs: Vec<String>,
    /// What its repos' languages say it needs, as last read from GitHub.
    #[serde(default)]
    pub needs_read: Vec<String>,
    /// The person set `needs` themself, so it no longer follows the repos.
    #[serde(default)]
    pub needs_own: bool,
    /// The base branch of every repo without its own; `None` while each uses its own default.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base_branch: Option<String>,
    /// What new branch names start with, `""` for nothing; `None` while the app that starts a
    /// session sends its own.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub branch_prefix: Option<String>,
    /// Pull requests open as drafts unless asked otherwise; `None` while the app's choice holds.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pr_draft: Option<bool>,
    /// The first repo's [`ProjectRepo::base`].
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base: Option<String>,
}

/// One repo of a [`Project`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProjectRepo {
    /// Its id.
    pub id: ProjectRepoId,
    /// Short and unique in the project, like `api`; a session's folder for it gets this name.
    pub name: String,
    /// The repo machines clone.
    pub repo_url: String,
    /// The repo's own default branch, as GitHub or whoever added it said.
    pub default_branch: Option<String>,
    /// Its place in the project, from 0; the first is the project's `repo_url`.
    pub position: u32,
    /// The base branch set for this repo alone; `None` while it follows the project's.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base_branch: Option<String>,
    /// The base in force: the repo's `base_branch`, else the project's, else `default_branch`.
    /// Sessions start from it and pull requests target it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base: Option<String>,
}

impl ProjectRepo {
    /// The name a repo gets when none is given: the last part of its URL without `.git`, so
    /// `https://github.com/example/lanterna-api.git` and `git@host:example/lanterna-api` are
    /// both `lanterna-api`.
    #[must_use]
    pub fn name_from_url(url: &str) -> &str {
        let url = url.trim_end_matches('/');
        let last = url.rsplit(['/', ':']).next().unwrap_or(url);
        last.strip_suffix(".git").unwrap_or(last)
    }
}
