//! Lore's reads beside a note: History, links, search, today's note and Trash.

use ainkrad_protocol::api;
use laravel::auth::Authenticated;
use laravel::prelude::*;
use laravel::time::civil::Date;
use serde::Deserialize;

use crate::http::errors::problem;
use crate::lore::{By, full, notes, search, seed};
use crate::models::{Device, Note};

#[derive(Deserialize)]
pub struct VersionParams {
    n: u64,
}

#[laravel::query]
pub struct Search {
    #[validate(required.message("Type something to search for."), max_length(200))]
    q: String,
    #[default = false]
    titles: bool,
    #[default = false]
    trashed: bool,
    #[default = 30]
    #[validate(min_value(1), max_value(100))]
    limit: u64,
}

#[laravel::query]
pub struct Today {
    #[validate(regex(r"\A\d{4}-\d{2}-\d{2}\z").message("A date is YYYY-MM-DD."))]
    date: Option<String>,
    #[validate(max_length(64))]
    template_id: Option<String>,
}

/// `GET /api/lore/notes/{note}/versions`.
pub async fn versions(note: Note) -> laravel::Result<Json<Vec<api::NoteVersion>>> {
    Ok(Json(notes::versions(&note).await?))
}

/// `GET /api/lore/notes/{note}/versions/{n}`.
pub async fn version(
    note: Note,
    Params(params): Params<VersionParams>,
) -> laravel::Result<Json<api::NoteVersionBody>> {
    Ok(Json(notes::version(&note, params.n).await?))
}

/// `POST /api/lore/notes/{note}/versions/{n}/restore`.
pub async fn restore_version(
    note: Note,
    Params(params): Params<VersionParams>,
    Authenticated(device): Authenticated<Device>,
) -> laravel::Result<Json<api::Note>> {
    let by = By::from(&device);
    Ok(Json(notes::restore_version(&note.id, params.n, &by).await?))
}

/// `GET /api/lore/notes/{note}/links`.
pub async fn links(note: Note) -> laravel::Result<Json<api::NoteLinks>> {
    Ok(Json(search::links(&note).await?))
}

/// `GET /api/lore/search?q&titles&trashed&limit`.
pub async fn search(Query(input): Query<Search>) -> laravel::Result<Json<Vec<api::NoteHit>>> {
    let hits = search::search(input.q.trim(), input.titles, input.trashed, input.limit).await?;
    Ok(Json(hits))
}

/// `GET /api/lore/today?date&template_id`: made from a template the first time.
pub async fn today(
    Authenticated(device): Authenticated<Device>,
    Query(input): Query<Today>,
) -> laravel::Result<Json<api::Note>> {
    let day = match input.date.as_deref() {
        Some(date) => date
            .parse::<Date>()
            .map_err(|_| problem(400, "That date isn't a day on the calendar."))?,
        None => seed::utc_today(),
    };
    let note = seed::today(day, input.template_id.as_deref(), &By::from(&device)).await?;
    Ok(Json(full(&note).await?))
}

/// `DELETE /api/lore/trash`: every trashed note, forever.
pub async fn empty_trash() -> laravel::Result<Json<api::TrashEmptied>> {
    Ok(Json(api::TrashEmptied {
        deleted: notes::empty_trash().await?,
    }))
}

/// `DELETE /api/lore/trash/{note}`: one trashed note, forever.
pub async fn delete_forever(note: Note) -> laravel::Result<StatusCode> {
    notes::delete_forever(note).await?;
    Ok(StatusCode::NO_CONTENT)
}
