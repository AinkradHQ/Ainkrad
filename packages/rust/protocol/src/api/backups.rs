//! Core's database backups (`/api/core/backups`): names, sizes and times only, never contents.

use jiff::Timestamp;
use serde::{Deserialize, Serialize};

/// A backup file in Core's backups folder.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CoreBackup {
    /// `core-<UTC time>.dump` (daily), `manual-<UTC time>.dump` (Back Up Now), or
    /// `before-restore-<UTC time>.dump` (a restore's safety copy).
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
    /// For how many days a daily backup is kept: the newest of each UTC day.
    pub keep: u32,
    /// How many on-demand backups are kept, apart from the daily ones.
    pub manual_keep: u32,
    /// The UTC hour of the daily backup; 24 or more: no daily backup.
    pub hour: u32,
    /// Newest first.
    pub backups: Vec<CoreBackup>,
    /// How the last run went; none before the first.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last: Option<BackupRun>,
}

/// A size for people: `512 B`, `482.1 KB`, `12.4 MB`, `1.2 GB` (powers of 1000, as Finder).
pub fn size_text(bytes: u64) -> String {
    let n = bytes as f64;
    match bytes {
        0..1_000 => format!("{bytes} B"),
        1_000..1_000_000 => format!("{:.1} KB", n / 1e3),
        1_000_000..1_000_000_000 => format!("{:.1} MB", n / 1e6),
        _ => format!("{:.1} GB", n / 1e9),
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn sizes_read_as_finder_shows_them() {
        assert_eq!(super::size_text(512), "512 B");
        assert_eq!(super::size_text(482_133), "482.1 KB");
        assert_eq!(super::size_text(12_400_000), "12.4 MB");
        assert_eq!(super::size_text(1_200_000_000), "1.2 GB");
    }
}
