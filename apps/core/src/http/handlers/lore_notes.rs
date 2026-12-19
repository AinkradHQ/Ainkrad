use ainkrad_protocol::api;
use laravel::auth::Authenticated;
use laravel::prelude::*;
use laravel::time::civil::Date;
use laravel::validation::{InvalidInput, Sometimes};

use crate::lore::notes::{self, Edit, Saved};
use crate::lore::{self, By, Draft, seed};
use serde::{Deserialize, Serialize};

use crate::models::{Device, Note, NoteFolder};

#[laravel::query]
pub struct Filter {
    /// A folder id, or `none`.
    #[validate(max_length(64))]
    folder: Option<String>,
    pinned: Option<bool>,
    #[default = false]
    trashed: bool,
    sort: Option<Sort>,
    #[default = 1000]
    #[validate(min_value(1), max_value(5000))]
    limit: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Sort {
    Updated,
    Title,
}

#[laravel::input]
#[validate(authenticated)]
pub struct NewNote {
    #[validate(max_length(200), not_regex(r"[\x00-\x1f\x7f]|\[\[|\]\]|\|").message("A title can't hold control characters, [[, ]] or |."))]
    title: Option<String>,
    /// Checked in `lore::check_body`; never trimmed.
    body: Option<String>,
    #[validate(exists(NoteFolder::id, filter = NoteFolder::deleted_at.is_null()).message("Pick a folder that still exists."))]
    folder_id: Option<String>,
    #[validate(max_length(64))]
    template_id: Option<String>,
    /// The client's date, YYYY-MM-DD, for a template's `{{date}}`; Core's UTC date otherwise.
    #[validate(regex(r"\A\d{4}-\d{2}-\d{2}\z").message("A date is YYYY-MM-DD."))]
    date: Option<String>,
    pinned: Option<bool>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct EditNote {
    #[validate(min_value(1))]
    base_version: Option<u64>,
    #[validate(required.message("Give the note a title."), max_length(200), not_regex(r"[\x00-\x1f\x7f]|\[\[|\]\]|\|").message("A title can't hold control characters, [[, ]] or |."))]
    title: Sometimes<String>,
    /// `""` arrives as null: an empty body.
    body: Sometimes<Option<String>>,
    #[validate(exists(NoteFolder::id, filter = NoteFolder::deleted_at.is_null()).message("Pick a folder that still exists."))]
    folder_id: Sometimes<Option<String>>,
    pinned: Sometimes<bool>,
}

fn present<T>(field: Sometimes<T>) -> Option<T> {
    match field {
        Sometimes::Present(value) => Some(value),
        Sometimes::Missing => None,
    }
}

/// `GET /api/lore/notes`: without bodies, newest change first.
pub async fn index(Query(filter): Query<Filter>) -> laravel::Result<Json<Vec<api::NoteSummary>>> {
    seed::seed().await?;
    let query = Note::query()
        .when(filter.trashed, |q| q.filter(Note::deleted_at.is_not_null()))
        .when(!filter.trashed, |q| q.filter(Note::deleted_at.is_null()))
        .when_some(filter.pinned, |q, pinned| q.filter(Note::pinned.eq(pinned)))
        .when_some(filter.folder, |q, folder| match folder.as_str() {
            "none" => q.filter(Note::folder_id.is_null()),
            _ => q.filter(Note::folder_id.eq(folder)),
        });
    let query = match (filter.sort, filter.trashed) {
        (Some(Sort::Title), _) => query.order_by(Note::title),
        (_, true) => query.latest(Note::deleted_at),
        _ => query.latest(Note::updated_at),
    };
    let notes = query.limit(filter.limit).get().await?;
    Ok(Json(lore::summaries(&notes).await?))
}

/// `POST /api/lore/notes`: blank, or from a template.
pub async fn store(
    Authenticated(device): Authenticated<Device>,
    Valid(input): Valid<NewNote>,
) -> laravel::Result<(StatusCode, Json<api::Note>)> {
    let mut errors = InvalidInput::new();
    if input.body.is_some() && input.template_id.is_some() {
        errors.add("template_id", "Send a body or a template, not both.");
    }
    let body = lore::normalized(input.body.as_deref().unwrap_or_default());
    lore::check_body(&mut errors, "body", &body);
    let day = match input.date.as_deref().map(str::parse::<Date>) {
        Some(Ok(day)) => day,
        Some(Err(_)) => {
            errors.add("date", "That isn't a day on the calendar.");
            seed::utc_today()
        }
        None => seed::utc_today(),
    };
    if !errors.is_empty() {
        return Err(errors.into());
    }
    seed::seed().await?;
    let title = (input.title.as_deref())
        .map(lore::clipped)
        .filter(|t| !t.is_empty())
        .unwrap_or_else(|| "Untitled".into());
    let body = match &input.template_id {
        Some(id) => {
            let today = day;
            seed::filled(
                &seed::template(id, "template_id").await?.body,
                &title,
                today,
            )
        }
        None => body,
    };
    let draft = Draft {
        title,
        body,
        folder_id: input.folder_id,
        pinned: input.pinned.unwrap_or(false),
        day: None,
    };
    let note = lore::create(draft, &By::from(&device)).await?;
    Ok((StatusCode::CREATED, Json(lore::full(&note).await?)))
}

/// `GET /api/lore/notes/{note}`.
pub async fn show(note: Note) -> laravel::Result<Json<api::Note>> {
    Ok(Json(lore::full(&note).await?))
}

/// `PATCH /api/lore/notes/{note}`: a save, merged when its base is stale; 409 with both
/// sides when the same lines changed.
pub async fn update(
    note: Note,
    Authenticated(device): Authenticated<Device>,
    Valid(input): Valid<EditNote>,
) -> laravel::Result<Response> {
    let edit = Edit {
        base_version: input.base_version,
        title: present(input.title).map(|t| lore::clipped(&t)),
        body: present(input.body).map(|b| lore::normalized(&b.unwrap_or_default())),
        folder_id: present(input.folder_id),
        pinned: present(input.pinned),
    };
    let mut errors = InvalidInput::new();
    if (edit.title.is_some() || edit.body.is_some()) && edit.base_version.is_none() {
        errors.add("base_version", "Send the version you edited from.");
    }
    if let Some(body) = &edit.body {
        lore::check_body(&mut errors, "body", body);
    }
    if !errors.is_empty() {
        return Err(errors.into());
    }
    Ok(
        match notes::edit(&note.id, edit, &By::from(&device)).await? {
            Saved::Note(note) => Json(*note).into_response(),
            Saved::Conflict(conflict) => (StatusCode::CONFLICT, Json(*conflict)).into_response(),
        },
    )
}

/// `DELETE /api/lore/notes/{note}`: to Trash.
pub async fn destroy(note: Note) -> laravel::Result<StatusCode> {
    notes::trash(note).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `POST /api/lore/notes/{note}/restore`: out of Trash.
pub async fn restore(note: Note) -> laravel::Result<Json<api::Note>> {
    Ok(Json(notes::restore(note).await?))
}

/// `POST /api/lore/notes/{note}/duplicate`.
pub async fn duplicate(
    note: Note,
    Authenticated(device): Authenticated<Device>,
) -> laravel::Result<(StatusCode, Json<api::Note>)> {
    let copy = notes::duplicate(&note, &By::from(&device)).await?;
    Ok((StatusCode::CREATED, Json(lore::full(&copy).await?)))
}
