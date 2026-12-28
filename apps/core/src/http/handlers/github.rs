//! `/api/github`: GitHub connections on Core, and repos for the project picker.

use ainkrad_protocol::api::{GitHubBranches, GitHubCode, GitHubConnection, GitHubRepo};
use laravel::auth::Authenticated;
use laravel::prelude::*;

use crate::github;
use crate::models::Device;

#[laravel::query]
pub struct List {
    #[default]
    refresh: bool,
}

/// `GET /api/github?refresh`: the connections, first to last.
pub async fn index(Query(list): Query<List>) -> laravel::Result<Json<Vec<GitHubConnection>>> {
    Ok(Json(github::connections::list(list.refresh).await?))
}

/// `POST /api/github/login`: a code to show; the result arrives as an event.
pub async fn store(
    Authenticated(device): Authenticated<Device>,
) -> laravel::Result<Json<GitHubCode>> {
    Ok(Json(github::start(&device).await?))
}

#[laravel::input]
#[validate(authenticated)]
pub struct Token {
    #[validate(required, max_length(255))]
    token: String,
}

/// `POST /api/github/token`: connects the account a personal access token belongs to.
pub async fn token(
    Authenticated(device): Authenticated<Device>,
    Valid(input): Valid<Token>,
) -> laravel::Result<(StatusCode, Json<GitHubConnection>)> {
    let added = github::connect_token(input.token, &device).await?;
    Ok((StatusCode::CREATED, Json(added)))
}

/// `DELETE /api/github/login`: cancels the device login in progress.
pub async fn cancel() -> laravel::Result<StatusCode> {
    github::cancel().await?;
    Ok(StatusCode::NO_CONTENT)
}

#[laravel::input]
#[validate(authenticated)]
pub struct Move {
    #[validate(required, min_value(1))]
    priority: u32,
}

/// `PATCH /api/github/{id}`: moves a connection.
pub async fn update(
    Params(id): Params<String>,
    Valid(input): Valid<Move>,
) -> laravel::Result<Json<GitHubConnection>> {
    Ok(Json(
        github::connections::move_to(&id, input.priority).await?,
    ))
}

/// `DELETE /api/github/{id}`.
pub async fn destroy(Params(id): Params<String>) -> laravel::Result<StatusCode> {
    github::connections::delete(&id).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[laravel::query]
pub struct Search {
    #[validate(max_length(256))]
    q: Option<String>,
}

/// `GET /api/github/repos?q=`.
pub async fn repos(Query(search): Query<Search>) -> laravel::Result<Json<Vec<GitHubRepo>>> {
    Ok(Json(github::repos(search.q.as_deref()).await?))
}

/// `GET /api/github/repos/{owner}/{repo}/branches`.
pub async fn branches(
    Params((owner, repo)): Params<(String, String)>,
) -> laravel::Result<Json<GitHubBranches>> {
    Ok(Json(github::branches(&owner, &repo).await?))
}
