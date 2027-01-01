use ainkrad_protocol::api;
use laravel::prelude::*;

use crate::github;
use crate::http::errors::problem;
use crate::models::Session;

#[laravel::query]
pub struct Which {
    repo: Option<String>,
    branch: Option<String>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct Edit {
    #[validate(max_length(100))]
    repo: Option<String>,
    #[validate(max_length(200))]
    branch: Option<String>,
    #[validate(min_length(1), max_length(256))]
    title: Option<String>,
    #[validate(max_length(65536))]
    body: Option<String>,
    /// True takes it out of draft.
    ready: Option<bool>,
}

/// `GET /api/sessions/{session}/pr?repo&branch`: a pull request it opened, as GitHub has it now.
pub async fn show(
    session: Session,
    Query(which): Query<Which>,
) -> laravel::Result<Json<api::PullRequestText>> {
    let url = address(&session, which.repo.as_deref(), which.branch.as_deref())?;
    Ok(Json(github::read_pr(url).await?))
}

/// `PATCH /api/sessions/{session}/pr`: its title and description, and out of draft.
pub async fn update(
    session: Session,
    Valid(input): Valid<Edit>,
) -> laravel::Result<Json<api::PullRequestText>> {
    let url = address(&session, input.repo.as_deref(), input.branch.as_deref())?;
    let (title, body) = (input.title.as_deref(), input.body.as_deref());
    let ready = input.ready.unwrap_or(false);
    Ok(Json(github::edit_pr(url, title, body, ready).await?))
}

/// The web address of a pull request the session opened: the one of `branch` (in `repo`, when
/// its branches span repos); with no branch named, the one of the branch checked out, or its
/// only one.
fn address<'a>(
    session: &'a Session,
    repo: Option<&str>,
    branch: Option<&str>,
) -> laravel::Result<&'a str> {
    let open: Vec<(&str, &str)> = (session.branches.0.iter())
        .filter(|b| repo.is_none_or(|repo| b.repo.as_deref() == Some(repo)))
        .filter_map(|b| Some((b.name.as_str(), b.pr_url.as_deref()?)))
        .collect();
    let named = |wanted: &str| open.iter().find(|(name, _)| *name == wanted);
    let found = match (branch, open.as_slice()) {
        (Some(branch), _) => named(branch),
        (None, [only]) => Some(only),
        (None, _) => session.branch.as_deref().and_then(named),
    };
    found
        .map(|(_, url)| *url)
        .ok_or_else(|| problem(409, "That branch has no pull request open."))
}
