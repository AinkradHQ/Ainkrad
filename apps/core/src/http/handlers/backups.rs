use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::backups::{self, Backups, Kind};
use crate::http::errors::problem;

/// `GET /api/core/backups`: names, sizes and times; never a backup's contents.
pub async fn index() -> Json<api::CoreBackups> {
    Json(backups::index(&Backups::from_config()))
}

/// `POST /api/core/backups`: one on-demand backup now (`manual-…`). It runs on its own task, so a client that hangs up
/// doesn't stop pg_dump halfway.
pub async fn store() -> laravel::Result<(StatusCode, Json<api::CoreBackup>)> {
    let backups = Backups::from_config();
    let made = laravel::task::spawn(async move { backups::run(&backups, Kind::Manual).await })
        .await
        .map_err(|_| problem(500, "Couldn't back up: the backup stopped unexpectedly."))?
        .map_err(|error| problem(500, format!("Couldn't back up: {error}")))?;
    Ok((StatusCode::CREATED, Json(made)))
}
