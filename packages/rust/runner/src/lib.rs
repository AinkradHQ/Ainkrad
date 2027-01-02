//! The machine side of Ainkrad: it joins a Core, keeps one link to it, and runs AI sessions
//! through ACP agents in git worktrees. A library: the `ainkrad` binary (`apps/cli`) is its
//! only front end, behind `ainkrad machine …`. Unix only (macOS and Linux).
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

use std::path::PathBuf;

mod acp;
pub mod agents;
pub mod asks;
mod diff;
pub mod github;
pub mod hosts;
pub mod join;
pub mod link;
pub mod logins;
pub mod machine;
pub mod mcp;
pub mod outbox;
mod output;
pub mod release;
mod requests;
mod self_update;
pub mod service;
pub mod session;
pub mod state;
pub mod status;
pub mod terminal;
mod text;
pub mod tools;
pub mod workspace;

/// What can go wrong, each said as one sentence the person can act on.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// Joining twice would orphan the first token.
    #[error(
        "This machine is already joined to {core} (its folder: {}). To join another Core, run \
         `ainkrad machine leave` first, then join again.",
        dir.display()
    )]
    AlreadyJoined {
        /// The Core it is joined to.
        core: String,
        /// The state folder that holds its token.
        dir: PathBuf,
    },
    /// Not an http(s) URL.
    #[error("`{0}` is not a Core address: use one starting with https:// or http://")]
    BadUrl(String),
    /// Core answered with an error.
    #[error("Core said: {0}")]
    Core(String),
    /// Core answered 404 (`not_found`): what was asked for isn't there.
    #[error("Core said: {0}")]
    NotFound(String),
    /// Core could not be reached, or answered with something that isn't the API.
    #[error("Couldn't talk to Core at {url}: {reason}")]
    Unreachable {
        /// The Core address.
        url: String,
        /// What failed.
        reason: String,
    },
    /// The machine put a new version in place and stopped, for its service to start it.
    #[error("Updated: the machine service starts the new version.")]
    Updated,
    /// Core no longer knows this machine's token.
    #[error(
        "This machine was removed from Core at {core} (its folder: {}). Run `ainkrad machine \
         leave` to clean up; to join again, then paste a new join line from the app.",
        dir.display()
    )]
    Revoked {
        /// The Core that removed it.
        core: String,
        /// The state folder that still holds the old token.
        dir: PathBuf,
    },
    /// Core refused the token: it was revoked, or never valid.
    #[error("{0}")]
    Unauthenticated(String),
    /// A command that can't go on, with what to do next.
    #[error("{0}")]
    Cli(String),
    /// A command for a connected computer, before `ainkrad connect`.
    #[error("Not connected to a Core. Run: ainkrad connect <url> --code XXXX-XXXX")]
    NotConnected,
    /// `machine run` before `machine join`.
    #[error(
        "This machine hasn't joined a Core yet. Run: ainkrad machine join <url> --code XXXX-XXXX"
    )]
    NotJoined,
    /// No place for the state folder.
    #[error("No home folder: set HOME, or AINKRAD_MACHINE_DIR for the state folder.")]
    NoHome,
    /// A state file could not be read or written.
    #[error("{}: {source}", path.display())]
    Io {
        /// The file or folder.
        path: PathBuf,
        /// Why.
        source: std::io::Error,
    },
    /// `ainkrad login <agent>` couldn't capture or store the login.
    #[error("{0}")]
    Login(String),
    /// The machine service couldn't be installed, started or stopped.
    #[error("The machine service: {0}")]
    Service(String),
    /// A git command failed, with git's own last line.
    #[error("{0}")]
    Git(String),
    /// The session has no repo, or no worktree, on this machine.
    #[error("This machine has no repo for this AI Session.")]
    NoRepo,
    /// A push from a worktree with no branch, and none was named.
    #[error("Name a branch for these changes first.")]
    NoBranchName,
    /// The name is taken by another branch.
    #[error("A branch `{0}` already exists.")]
    BranchExists(String),
    /// git refuses the name.
    #[error("`{0}` isn't a branch name git accepts")]
    BadBranchName(String),
    /// None of the session's branches has the name.
    #[error("This AI Session has no branch `{0}`.")]
    NoSuchBranch(String),
    /// The branch the session started from, which is never its own.
    #[error("`{0}` is the branch this AI Session started from.")]
    BaseBranch(String),
    /// The branch checked out isn't the one Core expected, so a rename would hit the wrong one.
    #[error("The branch checked out changed on the machine.")]
    BranchMoved,
    /// A session across repos was asked to change one without naming which.
    #[error("Name which of this AI Session's repos this is for.")]
    RepoRequired,
    /// The session has no repo with the name.
    #[error("This AI Session has no repo `{0}`.")]
    NoSuchRepo(String),
    /// GitHub refused a push that changes a workflow file, for a token that may not write them.
    #[error("GitHub refused the push: its token may not change workflow files.")]
    WorkflowRefused,
    /// A repo name that can't be a folder name, or one that is there twice.
    #[error(
        "`{0}` can't name a repo's folder: use letters, digits, `-`, `_` and `.`, each name once."
    )]
    BadRepoName(String),
    /// A patch to take back no longer matches the files, with git's last line.
    #[error("That change no longer matches the file: {0}")]
    PatchMismatch(String),
    /// A state file is there but can't be read as what it should be.
    #[error("{} is damaged: {message}", path.display())]
    BadFile {
        /// The file.
        path: PathBuf,
        /// What is wrong with it.
        message: String,
    },
}

impl Error {
    /// What Core is told went wrong, so it can say it without reading the text.
    pub fn reply_code(&self) -> ainkrad_protocol::link::ReplyError {
        use ainkrad_protocol::link::ReplyError;
        match self {
            Self::NoRepo => ReplyError::NoRepo,
            Self::NoBranchName => ReplyError::NoBranchName,
            Self::BranchExists(_) => ReplyError::BranchExists,
            Self::BadBranchName(_) => ReplyError::BadBranchName,
            Self::NoSuchBranch(_) => ReplyError::NoSuchBranch,
            Self::BaseBranch(_) => ReplyError::BaseBranch,
            Self::BranchMoved => ReplyError::BranchMoved,
            Self::PatchMismatch(_) => ReplyError::PatchMismatch,
            Self::RepoRequired => ReplyError::RepoRequired,
            Self::NoSuchRepo(_) => ReplyError::NoSuchRepo,
            Self::WorkflowRefused => ReplyError::WorkflowRefused,
            _ => ReplyError::Other,
        }
    }
}

/// The result of everything here.
pub type Result<T, E = Error> = std::result::Result<T, E>;
