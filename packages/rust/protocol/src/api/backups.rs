//! Core's database backups (`/api/core/backups`): names, sizes and times only, never contents.

use jiff::Timestamp;
use serde::{Deserialize, Serialize};

/// A backup file in Core's backups folder.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CoreBackup {
    /// `core-<UTC time>.dump`, or `before-restore-<UTC time>.dump` for a restore's safety copy.
    pub name: String,
    /// Bytes.
    pub size: u64,
    /// When it was written.
    pub created_at: Timestamp,
}

/// How the last backup run went, kept across restarts.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BackupRun {
    /// When it started.
    pub at: Timestamp,
    /// It wrote a backup.
    pub ok: bool,
    /// Only when it failed: why, in a sentence.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    /// Only when it succeeded: the backup it wrote.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub backup: Option<CoreBackup>,
}

/// `GET /api/core/backups`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CoreBackups {
    /// Where the backups are kept, on the Core box.
    pub folder: String,
    /// How many daily backups are kept.
    pub keep: u32,
    /// The UTC hour of the daily backup; 24 or more: no daily backup.
    pub hour: u32,
    /// Newest first.
    pub backups: Vec<CoreBackup>,
    /// How the last run went; none before the first.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last: Option<BackupRun>,
}
