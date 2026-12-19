use ainkrad_protocol::api;
use laravel::model::model;
use laravel::time::Timestamp;
use laravel::time::civil::Date;

/// A Lore note. Trashing one sets `deleted_at`; Empty Trash deletes the row, its versions and
/// its links.
#[model]
pub struct Note {
    pub id: String,
    pub folder_id: Option<String>,
    pub title: String,
    pub body: String,
    /// Kept beside the body so lists never read bodies.
    pub preview: String,
    pub pinned: bool,
    pub version: i64,
    pub word_count: i32,
    pub tasks_done: i32,
    pub tasks_total: i32,
    pub day: Option<Date>,
    pub updated_by: Option<String>,
    /// `daily` for the seeded Daily template, which today's note starts from.
    pub role: Option<String>,
    pub deleted_at: Option<Timestamp>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl Note {
    /// As lists show it, with how many live notes link here.
    pub fn to_summary(&self, linked_count: u32) -> api::NoteSummary {
        api::NoteSummary {
            id: self.id.clone().into(),
            folder_id: self.folder_id.clone().map(Into::into),
            title: self.title.clone(),
            preview: self.preview.clone(),
            pinned: self.pinned,
            version: self.version.unsigned_abs(),
            word_count: self.word_count.unsigned_abs(),
            tasks: (self.tasks_total > 0).then(|| api::NoteTasks {
                done: self.tasks_done.unsigned_abs(),
                total: self.tasks_total.unsigned_abs(),
            }),
            linked_count,
            day: self.day,
            updated_by: self.updated_by.clone(),
            created_at: self.created_at,
            updated_at: self.updated_at,
            deleted_at: self.deleted_at,
        }
    }

    /// What a `note.*` event carries: never the body.
    pub fn to_ref(&self, device: Option<&str>) -> api::NoteRef {
        api::NoteRef {
            id: self.id.clone().into(),
            title: self.title.clone(),
            folder_id: self.folder_id.clone().map(Into::into),
            version: self.version.unsigned_abs(),
            device: device.map(str::to_owned),
        }
    }
}

/// A folder of notes, one level. Deleting one hides it (`deleted_at`) so it can be restored.
#[model]
pub struct NoteFolder {
    pub id: String,
    pub name: String,
    /// `daily` or `templates` for the two seeded folders.
    pub kind: Option<String>,
    pub position: i32,
    pub deleted_at: Option<Timestamp>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl NoteFolder {
    /// As the API shows it.
    pub fn to_api(&self, note_count: u32) -> api::NoteFolder {
        api::NoteFolder {
            id: self.id.clone().into(),
            name: self.name.clone(),
            kind: self.kind.clone().map(|kind| match kind.as_str() {
                "daily" => api::FolderKind::Daily,
                "templates" => api::FolderKind::Templates,
                _ => api::FolderKind::Other(kind),
            }),
            position: self.position,
            note_count,
            created_at: self.created_at,
        }
    }
}
