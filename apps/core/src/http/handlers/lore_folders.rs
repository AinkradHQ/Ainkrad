use ainkrad_protocol::api;
use laravel::prelude::*;
use laravel::validation::Sometimes;

use crate::lore::folders;
use crate::models::NoteFolder;

#[laravel::input]
#[validate(authenticated)]
pub struct NewFolder {
    #[validate(required.message("Give the folder a name."), max_length(100), not_regex(r"[\x00-\x1f\x7f]").message("A name can't hold control characters."))]
    name: String,
    position: Option<i32>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct EditFolder {
    #[validate(required.message("Give the folder a name."), max_length(100), not_regex(r"[\x00-\x1f\x7f]").message("A name can't hold control characters."))]
    name: Sometimes<String>,
    position: Sometimes<i32>,
}

/// `GET /api/lore/folders`.
pub async fn index() -> laravel::Result<Json<Vec<api::NoteFolder>>> {
    Ok(Json(folders::list().await?))
}

/// `POST /api/lore/folders`.
pub async fn store(
    Valid(input): Valid<NewFolder>,
) -> laravel::Result<(StatusCode, Json<api::NoteFolder>)> {
    let folder = folders::create(input.name.trim().to_owned(), input.position).await?;
    Ok((StatusCode::CREATED, Json(folder)))
}

/// `PATCH /api/lore/folders/{note_folder}`.
pub async fn update(
    folder: NoteFolder,
    Valid(input): Valid<EditFolder>,
) -> laravel::Result<Json<api::NoteFolder>> {
    let name = match input.name {
        Sometimes::Present(name) => Some(name.trim().to_owned()),
        Sometimes::Missing => None,
    };
    let position = match input.position {
        Sometimes::Present(position) => Some(position),
        Sometimes::Missing => None,
    };
    Ok(Json(folders::edit(folder, name, position).await?))
}

/// `DELETE /api/lore/folders/{note_folder}`: its notes go to Trash.
pub async fn destroy(folder: NoteFolder) -> laravel::Result<StatusCode> {
    folders::delete(folder).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `POST /api/lore/folders/{note_folder}/restore`: the Undo of a delete.
pub async fn restore(folder: NoteFolder) -> laravel::Result<Json<api::NoteFolder>> {
    Ok(Json(folders::restore(folder).await?))
}
