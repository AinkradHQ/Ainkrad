//! `/api/github`: log in to GitHub once on Core, and list repos for the project picker.

use ainkrad_protocol::api::{GitHubBranches, GitHubCode, GitHubRepo, GitHubStatus};
use laravel::auth::Authenticated;
use laravel::prelude::*;

use crate::github;
use crate::models::Device;

/// `GET /api/github`.
pub async fn show() -> laravel::Result<Json<GitHubStatus>> {
    Ok(Json(github::status().await?))
}

/// `POST /api/github/login`: a code to show; the result arrives as an event.
pub async fn store(
    Authenticated(device): Authenticated<Device>,
) -> laravel::Result<Json<GitHubCode>> {
    Ok(Json(github::start(&device).await?))
}

/// `DELETE /api/github`.
pub async fn destroy() -> laravel::Result<StatusCode> {
    github::logout().await?;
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
