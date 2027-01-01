//! How many commits exist only on a branch: what deleting it would lose.

use std::collections::HashMap;

use laravel::http::client;
use serde_json::{Value, json};

use crate::github::API;

/// The most branches asked about at once.
// ponytail: the 30 oldest; a repo with more unmerged branches than that shows no count on the rest.
const MOST: usize = 30;

/// For each of `branches` (newest commit first), the commits GitHub finds on it and not on `base`, the repo's
/// default branch. Best effort: a branch GitHub doesn't answer for is left out, and so are all of them
/// when the question fails, since the facts are whole without it.
pub async fn of(
    owner: &str,
    name: &str,
    token: &str,
    base: &str,
    branches: &[&str],
) -> HashMap<String, u32> {
    let asked: Vec<&str> = branches.iter().rev().take(MOST).copied().collect();
    if asked.is_empty() {
        return HashMap::new();
    }
    // Names go as variables, never into the query's text.
    let mut variables = json!({ "owner": owner, "name": name, "base": base });
    let mut declared = String::new();
    let mut fields = String::new();
    for (i, branch) in asked.iter().enumerate() {
        variables[format!("b{i}")] = json!(format!("refs/heads/{branch}"));
        declared.push_str(&format!(", $b{i}: String!"));
        // The branch is the base of the comparison, so what it has and the default branch lacks is
        // what the default branch is "behind" by.
        fields.push_str(&format!(
            " b{i}: ref(qualifiedName: $b{i}) {{ compare(headRef: $base) {{ behindBy }} }}"
        ));
    }
    let query = format!(
        "query($owner: String!, $name: String!, $base: String!{declared}) {{ repository(owner: $owner, name: $name) {{{fields} }} }}"
    );
    let response = client::post(format!("{API}/graphql"))
        .token(token)
        .accept_json()
        .json(json!({ "query": query, "variables": variables }))
        .await;
    let answer: Value = match response.map(|r| (r.successful(), r.json::<Value>())) {
        Ok((true, Ok(answer))) => answer,
        _ => {
            tracing::warn!("GitHub didn't say which commits exist only on a repo's branches");
            return HashMap::new();
        }
    };
    let repository = &answer["data"]["repository"];
    (asked.iter().enumerate())
        .filter_map(|(i, branch)| {
            let only = repository[format!("b{i}")]["compare"]["behindBy"].as_u64()?;
            Some(((*branch).to_owned(), u32::try_from(only).ok()?))
        })
        .collect()
}
