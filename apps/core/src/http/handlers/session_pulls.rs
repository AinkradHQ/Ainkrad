use ainkrad_protocol::api::{self, SessionBranch};
use laravel::prelude::*;

use super::sessions::live;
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
    let session = live(session)?;
    let url = address(&session, which.repo.as_deref(), which.branch.as_deref())?;
    Ok(Json(github::read_pr(url).await?))
}

/// `PATCH /api/sessions/{session}/pr`: its title and description, and out of draft.
pub async fn update(
    session: Session,
    Valid(input): Valid<Edit>,
) -> laravel::Result<Json<api::PullRequestText>> {
    let session = live(session)?;
    let url = address(&session, input.repo.as_deref(), input.branch.as_deref())?;
    let (title, body) = (input.title.as_deref(), input.body.as_deref());
    let ready = input.ready.unwrap_or(false);
    Ok(Json(github::edit_pr(url, title, body, ready).await?))
}

/// The web address of a pull request the session opened: the one of `branch` (in `repo`, when
/// its branches span repos); with no branch named, its only one, or the one of the branch checked
/// out, the focused repo's first.
fn address<'a>(
    session: &'a Session,
    repo: Option<&str>,
    branch: Option<&str>,
) -> laravel::Result<&'a str> {
    let open: Vec<&SessionBranch> = (session.branches.0.iter())
        .filter(|b| b.pr_url.is_some())
        .filter(|b| repo.is_none_or(|repo| b.repo.as_deref() == Some(repo)))
        .collect();
    let wanted = match (branch, open.as_slice()) {
        (None, [only]) => Some(only.name.as_str()),
        _ => branch.or(session.branch.as_deref()),
    };
    let mut found: Vec<_> = (open.into_iter())
        .filter(|b| Some(b.name.as_str()) == wanted)
        .collect();
    if branch.is_none() && found.iter().any(|b| b.repo == session.focus) {
        found.retain(|b| b.repo == session.focus);
    }
    if found.len() > 1 {
        return Err(problem(
            422,
            "More than one repo has a pull request from that branch. Say which repo.",
        ));
    }
    (found.first().and_then(|b| b.pr_url.as_deref()))
        .ok_or_else(|| problem(409, "That branch has no pull request open."))
}
