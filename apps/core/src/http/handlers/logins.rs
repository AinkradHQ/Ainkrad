//! `/api/logins` (the owner's apps) and `/api/runner/logins` (machines): agent accounts. Values
//! go in, never out.

use std::collections::BTreeMap;

use ainkrad_protocol::api::{LoginInfo, LoginValue, LoginVersion};
use laravel::auth::Authenticated;
use laravel::prelude::*;

use crate::http::errors::problem;
use crate::logins;
use crate::models::Device;

/// An account's value, as an API key or what the agent's own login left.
#[laravel::input]
#[validate(authenticated)]
pub struct NewValue {
    #[validate(required, one_of("subscription", "api_key"))]
    kind: String,
    #[validate(max_length(10000))]
    value: Option<String>,
    env: Option<BTreeMap<String, String>>,
    files: Option<BTreeMap<String, String>>,
    /// Machines only, on a refresh: the version their copy came from.
    base_version: Option<u64>,
}

impl NewValue {
    fn into_value(self) -> laravel::Result<LoginValue> {
        login_value(&self.kind, self.value, self.env, self.files)
    }
}

fn login_value(
    kind: &str,
    value: Option<String>,
    env: Option<BTreeMap<String, String>>,
    files: Option<BTreeMap<String, String>>,
) -> laravel::Result<LoginValue> {
    match (kind, value) {
        ("api_key", Some(value)) if !value.is_empty() => Ok(LoginValue::ApiKey { value }),
        ("api_key", _) => Err(problem(422, "An API key login needs its value.")),
        _ => Ok(LoginValue::Subscription {
            env: env.unwrap_or_default(),
            files: files.unwrap_or_default(),
        }),
    }
}

#[laravel::input]
#[validate(authenticated)]
pub struct NewAccount {
    #[validate(required, max_length(32))]
    agent: String,
    #[validate(max_length(100))]
    label: Option<String>,
    #[validate(required, one_of("subscription", "api_key"))]
    kind: String,
    #[validate(max_length(10000))]
    value: Option<String>,
    env: Option<BTreeMap<String, String>>,
    files: Option<BTreeMap<String, String>>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct EditAccount {
    #[validate(max_length(100))]
    label: Option<String>,
    #[validate(min_value(1))]
    priority: Option<u32>,
}

/// `GET /api/logins`: every agent account Core holds, never their values.
pub async fn index() -> laravel::Result<Json<Vec<LoginInfo>>> {
    Ok(Json(logins::list().await?))
}

/// `POST /api/logins` (an app) and `POST /api/runner/logins` (a machine): adds an account after
/// the agent's others.
pub async fn store(
    Authenticated(device): Authenticated<Device>,
    Valid(input): Valid<NewAccount>,
) -> laravel::Result<(StatusCode, Json<LoginInfo>)> {
    let label = input
        .label
        .map(|l| l.trim().to_owned())
        .filter(|l| !l.is_empty());
    let value = login_value(&input.kind, input.value, input.env, input.files)?;
    let account = logins::add(input.agent, label, value, &device).await?;
    Ok((StatusCode::CREATED, Json(account)))
}

#[laravel::input]
#[validate(authenticated)]
pub struct Relogin {
    /// The account's agent, so a login can't land on another agent's account.
    #[validate(required, max_length(32))]
    agent: String,
    #[validate(required, one_of("subscription", "api_key"))]
    kind: String,
    #[validate(max_length(10000))]
    value: Option<String>,
    env: Option<BTreeMap<String, String>>,
    files: Option<BTreeMap<String, String>>,
}

/// `PUT /api/logins/{id}`: logs in to an account again.
pub async fn replace(
    Authenticated(device): Authenticated<Device>,
    Params(id): Params<String>,
    Valid(input): Valid<Relogin>,
) -> laravel::Result<Json<LoginInfo>> {
    let value = login_value(&input.kind, input.value, input.env, input.files)?;
    Ok(Json(
        logins::replace(&id, &input.agent, value, &device).await?,
    ))
}

/// `PATCH /api/logins/{id}`: renames or moves an account.
pub async fn update(
    Params(id): Params<String>,
    Valid(input): Valid<EditAccount>,
) -> laravel::Result<Json<LoginInfo>> {
    let label = input
        .label
        .map(|l| l.trim().to_owned())
        .filter(|l| !l.is_empty());
    Ok(Json(logins::edit(&id, label, input.priority).await?))
}

/// `DELETE /api/logins/{id}`.
pub async fn destroy(Params(id): Params<String>) -> laravel::Result<StatusCode> {
    logins::delete(&id).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `PUT /api/runner/logins/{id}`: a machine sends back a copy the agent refreshed.
pub async fn runner_update(
    Authenticated(device): Authenticated<Device>,
    Params(id): Params<String>,
    Valid(input): Valid<NewValue>,
) -> laravel::Result<Json<LoginVersion>> {
    let base = input.base_version;
    let version = logins::refresh(&id, input.into_value()?, base, &device).await?;
    Ok(Json(LoginVersion { version }))
}
