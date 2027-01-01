//! One pull request's own words on GitHub: read them, change them, and take it out of draft.

use ainkrad_protocol::api::PullRequestText;
use laravel::http::client;
use serde_json::{Value, json};

use super::repos::{refused, require_token_for};
use super::{API, github_repo};
use crate::http::errors::problem;

const NO_ANSWER: &str = "GitHub didn't answer about the pull request. Try again.";
const NOT_CHANGED: &str = "GitHub didn't take the change to the pull request. Try again.";
const READY: &str = "mutation($id: ID!) { markPullRequestReadyForReview(input: { pullRequestId: $id }) { pullRequest { isDraft } } }";

/// The pull request at `url` (its web address), as GitHub has it now.
pub async fn read_pr(url: &str) -> laravel::Result<PullRequestText> {
    let (at, token) = place(url).await?;
    let response = client::get(&at).token(&token).accept_json().await?;
    Ok(text(answer(response, &token, NO_ANSWER).await?)?.0)
}

/// Changes the title and description that are given, then takes it out of draft when `ready`.
/// REST can't do the last, so that goes through GraphQL with the pull request's node id.
pub async fn edit_pr(
    url: &str,
    title: Option<&str>,
    body: Option<&str>,
    ready: bool,
) -> laravel::Result<PullRequestText> {
    let (at, token) = place(url).await?;
    let response = if title.is_none() && body.is_none() {
        client::get(&at).token(&token).accept_json().await?
    } else {
        // Only what is given: a title alone leaves the description as it is.
        let mut change = serde_json::Map::new();
        change.extend(title.map(|title| ("title".to_owned(), json!(title))));
        change.extend(body.map(|body| ("body".to_owned(), json!(body))));
        client::patch(&at)
            .token(&token)
            .accept_json()
            .json(Value::Object(change))
            .await?
    };
    let (mut pr, node) = text(answer(response, &token, NOT_CHANGED).await?)?;
    if ready && pr.draft {
        let asked = json!({ "query": READY, "variables": { "id": node } });
        let response = client::post(format!("{API}/graphql"))
            .token(&token)
            .accept_json()
            .json(asked)
            .await?;
        let said = answer(response, &token, NOT_CHANGED).await?;
        // GraphQL answers 200 with `errors` when it refuses.
        let draft = &said["data"]["markPullRequestReadyForReview"]["pullRequest"]["isDraft"];
        pr.draft = draft.as_bool().ok_or_else(|| problem(502, NOT_CHANGED))?;
    }
    Ok(pr)
}

/// GitHub's API address of the pull request at web address `url`, and the token to ask with.
async fn place(url: &str) -> laravel::Result<(String, String)> {
    let found = url
        .rsplit_once("/pull/")
        .and_then(|(repo, number)| Some((github_repo(repo)?, number.parse::<u64>().ok()?)));
    let Some(((owner, repo), number)) = found else {
        return Err(problem(409, "That isn't a pull request on GitHub."));
    };
    let token = require_token_for(Some(&owner)).await?;
    Ok((format!("{API}/repos/{owner}/{repo}/pulls/{number}"), token))
}

/// GitHub's answer as JSON; a refused token marks its connection expired.
async fn answer(
    response: client::Response,
    token: &str,
    failed: &'static str,
) -> laravel::Result<Value> {
    if response.status() == 401 {
        return Err(refused(token).await?);
    }
    if !response.successful() {
        tracing::warn!(status = %response.status(), "GitHub refused a pull request call");
        return Err(problem(502, failed));
    }
    response.json().map_err(|_| problem(502, failed))
}

/// A pull request as GitHub's REST API sends it, with its node id for GraphQL.
fn text(pr: Value) -> laravel::Result<(PullRequestText, String)> {
    let read = || {
        Some(PullRequestText {
            number: pr["number"].as_u64()?,
            url: pr["html_url"].as_str()?.to_owned(),
            title: pr["title"].as_str()?.to_owned(),
            body: pr["body"].as_str().unwrap_or_default().to_owned(),
            draft: pr["draft"].as_bool()?,
        })
    };
    let node = pr["node_id"].as_str().unwrap_or_default().to_owned();
    read()
        .map(|pr| (pr, node))
        .ok_or_else(|| problem(502, NO_ANSWER))
}
