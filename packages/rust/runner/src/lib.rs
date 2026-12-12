//! The machine side of Ainkrad: it joins a Core, keeps one link to it, and runs AI sessions
//! through ACP agents in git worktrees. A library: the `ainkrad` binary (`apps/cli`) is its
//! only front end, behind `ainkrad machine …`. Unix only (macOS and Linux).
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

use std::path::PathBuf;

mod acp;
pub mod agents;
mod diff;
pub mod github;
pub mod join;
pub mod link;
pub mod logins;
pub mod machine;
pub mod outbox;
mod push;
pub mod service;
pub mod session;
pub mod state;
pub mod status;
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
    /// Core could not be reached, or answered with something that isn't the API.
    #[error("Couldn't talk to Core at {url}: {reason}")]
    Unreachable {
        /// The Core address.
        url: String,
        /// What failed.
        reason: String,
    },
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
    /// A state file is there but can't be read as what it should be.
    #[error("{} is damaged: {message}", path.display())]
    BadFile {
        /// The file.
        path: PathBuf,
        /// What is wrong with it.
        message: String,
    },
}

/// The result of everything here.
pub type Result<T, E = Error> = std::result::Result<T, E>;
