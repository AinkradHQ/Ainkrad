//! What Lore starts with, the first time it is used: the Daily and Templates folders and the
//! Daily, Meeting and Checklist templates. Templates are ordinary notes in Templates, so a deleted
//! one stays deleted. Also the today note, made from a template.

use ainkrad_protocol::ids::NoteFolderId;
use laravel::db;
use laravel::model::create;
use laravel::time::civil::Date;
use laravel::validation::InvalidInput;

use super::{By, Draft};
use crate::models::{Note, NoteFolder};

/// Serialises the first seed.
const LOCK: i64 = 0x41_4B_4C_52; // "AKLR"

const DAILY: &str = "# {{date}}\n## Plan\n\n## Notes\n\n## Tomorrow\n";
const MEETING: &str = "# {{title}}\n**When** {{date}} · **Who** {{who is there}}\n\n## Agenda\n- {{first topic}}\n\n## Decisions\n- {{what you decided}}\n\n## Actions\n- [ ] {{who does what, by when}}\n";
const CHECKLIST: &str =
    "# {{title}}\n{{the goal, in one line}}\n\n- [ ] {{first step}}\n- [ ] {{next step}}\n";

/// Seeds the folders and templates once; after that it only checks.
pub async fn seed() -> laravel::Result<()> {
    if folder("templates").await?.is_some() {
        return Ok(());
    }
    db::transaction(async |_| {
        db::query!("SELECT pg_advisory_xact_lock({LOCK})")
            .select()
            .await?;
        if folder("templates").await?.is_some() {
            return Ok(());
        }
        if folder("daily").await?.is_none() {
            make("Daily", "daily", 0).await?;
        }
        let templates = make("Templates", "templates", 1_000_000).await?;
        for (title, body) in [
            ("Daily", DAILY),
            ("Meeting", MEETING),
            ("Checklist", CHECKLIST),
        ] {
            let draft = Draft {
                title: title.into(),
                body: body.into(),
                folder_id: Some(templates.id.clone()),
                pinned: false,
                day: None,
                role: (title == "Daily").then(|| "daily".to_owned()),
            };
            super::create(draft, &By::core()).await?;
        }
        Ok(())
    })
    .await
}

async fn make(name: &str, kind: &str, position: i32) -> laravel::Result<NoteFolder> {
    let folder = create!(NoteFolder {
        id: String::from(NoteFolderId::generate()),
        name: name,
        kind: kind,
        position: position,
    })
    .await?;
    super::folders::announce("note_folder.created", &folder).await?;
    Ok(folder)
}

/// The seeded folder of this kind, even when renamed.
pub async fn folder(kind: &str) -> laravel::Result<Option<NoteFolder>> {
    NoteFolder::query()
        .filter(NoteFolder::kind.eq(kind))
        .first()
        .await
}

/// Core's date, in UTC.
pub fn utc_today() -> Date {
    laravel::now()
        .timestamp()
        .to_zoned_datetime(laravel::time::tz::TimeZone::UTC)
        .date()
}

/// The client's day, sent as `YYYY-MM-DD`; Core's UTC date when it sent none. Anything else is
/// a 422 at `field` on its errors: a malformed date and an impossible one say the same.
pub fn day_of(sent: Option<&str>, field: &str, errors: &mut InvalidInput) -> Date {
    let Some(sent) = sent else {
        return utc_today();
    };
    match sent.parse::<Date>() {
        Ok(day) if sent.len() == 10 => day,
        _ => {
            errors.add(field, "Give the date as YYYY-MM-DD, a day on the calendar.");
            utc_today()
        }
    }
}

/// "Saturday 19 December".
pub fn day_title(day: Date) -> String {
    day.strftime("%A %-d %B").to_string()
}

/// A template's body for a new note: `{{title}}` and `{{date}}` filled in.
pub fn filled(body: &str, title: &str, day: Date) -> String {
    body.replace("{{title}}", title)
        .replace("{{date}}", &day_title(day))
}

/// The live note of the Templates folder with this id: 422 at `field` otherwise.
pub async fn template(id: &str, field: &str) -> laravel::Result<Note> {
    let templates = folder("templates").await?.map(|f| f.id);
    let note = Note::find(id)
        .await?
        .filter(|n| n.deleted_at.is_none() && n.folder_id.is_some() && n.folder_id == templates);
    note.ok_or_else(|| {
        let mut errors = InvalidInput::new();
        errors.add(field, "Pick a template from the Templates folder.");
        errors.into()
    })
}

/// Today's note for `day`, made from `template_id` or the Daily template when there is none.
pub async fn today(day: Date, template_id: Option<&str>, by: &By) -> laravel::Result<Note> {
    seed().await?;
    if let Some(note) = live_day(day).await? {
        return Ok(note);
    }
    let body = match template_id {
        Some(id) => template(id, "template_id").await?.body,
        None => daily_template()
            .await?
            .map_or_else(|| DAILY.to_owned(), |t| t.body),
    };
    let title = day_title(day);
    let draft = Draft {
        body: filled(&body, &title, day),
        title,
        folder_id: folder("daily").await?.map(|f| f.id),
        pinned: false,
        day: Some(day),
        role: None,
    };
    match super::create(draft, by).await {
        // Another device made it first.
        Err(error) if db::is_unique_violation(&error) => live_day(day).await?.ok_or(error),
        made => made,
    }
}

async fn live_day(day: Date) -> laravel::Result<Option<Note>> {
    Note::query()
        .filter(Note::day.eq(day) & Note::deleted_at.is_null())
        .first()
        .await
}

/// The seeded Daily template, by its role: renaming it keeps it the Today note's template.
async fn daily_template() -> laravel::Result<Option<Note>> {
    let Some(templates) = folder("templates").await? else {
        return Ok(None);
    };
    Note::query()
        .filter(
            Note::folder_id.eq(&templates.id) & Note::role.eq("daily") & Note::deleted_at.is_null(),
        )
        .first()
        .await
}
