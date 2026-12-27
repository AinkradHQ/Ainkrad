//! Ainkrad updating itself (`/api/updates`): the newest signed release, and how Core's own update
//! went. Core checks once a day; its server's root update service installs.

use jiff::Timestamp;
use serde::{Deserialize, Serialize};

/// `GET /api/updates`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Updates {
    /// Core's version.
    pub current: String,
    /// The newest release, only when it is newer than Core.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub available: Option<Release>,
    /// When Core last looked; none yet since it started.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub checked_at: Option<Timestamp>,
    /// Only when the last look failed: why, in a sentence.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub check_error: Option<String>,
    /// Updates install on their own, at a quiet moment.
    pub auto: bool,
    /// Core's server can install an update (`ainkrad core install` set up its update service).
    pub installable: bool,
    /// Core's last update on its server, kept across the restart it causes.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub run: Option<UpdateRun>,
}

/// A signed release.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Release {
    /// Like `0.1.1`.
    pub version: String,
    /// What changed, as the release notes say it.
    #[serde(default)]
    pub notes: String,
}

/// How an update on Core's server is going, written there by `ainkrad core update --latest`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdateRun {
    /// Running, done or failed.
    pub state: UpdateState,
    /// The version it installs.
    pub version: String,
    /// While it runs: the step it is on, in a sentence.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub step: Option<String>,
    /// Only when it failed: why.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    /// When it last changed.
    pub at: Timestamp,
}

/// Where an update is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum UpdateState {
    /// Downloading or installing.
    Running,
    /// Installed, and Core answers on it.
    Done,
    /// It stopped; the version before is back.
    Failed,
}

/// `PATCH /api/updates`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdatesPatch {
    /// Install updates on their own.
    pub auto: bool,
}

/// How a machine's update is going, from the machine.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MachineUpdate {
    /// Where it is.
    pub state: MachineUpdateState,
    /// The version it installs.
    pub version: String,
    /// Only when it failed: why. The machine goes on with the version it has.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// Where a machine's update is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MachineUpdateState {
    /// Downloaded and checked; it installs when the AI Sessions there finish.
    Waiting,
    /// Swapping the new version in and restarting.
    Installing,
    /// It stopped; the machine goes on with the version it has.
    Failed,
    /// The machine runs inside the Mac app, which updates it.
    WithApp,
}
