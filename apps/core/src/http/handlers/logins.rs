//! `/api/logins` (the owner's apps) and `/api/runner/logins/{agent}` (machines). Values go in,
//! never out.

use std::collections::BTreeMap;

use ainkrad_protocol::api::{LoginInfo, LoginValue, LoginVersion};
use laravel::auth::Authenticated;
use laravel::prelude::*;

use crate::http::errors::problem;
use crate::logins::{self, Change};
use crate::models::Device;

#[laravel::input]
#[validate(authenticated)]
pub struct NewLogin {
    #[validate(required, one_of("subscription", "api_key"))]
    kind: String,
    #[validate(max_length(10000))]
    value: Option<String>,
    env: Option<BTreeMap<String, String>>,
    files: Option<BTreeMap<String, String>>,
    /// Machines only: the version their copy came from.
    base_version: Option<u64>,
}

impl NewLogin {
    fn into_change(self, agent: String, base_version: Option<u64>) -> laravel::Result<Change> {
        let value = match (self.kind.as_str(), self.value) {
            ("api_key", Some(value)) if !value.is_empty() => LoginValue::ApiKey { value },
            ("api_key", _) => return Err(problem(422, "An API key login needs its value.")),
            _ => LoginValue::Subscription {
                env: self.env.unwrap_or_default(),
                files: self.files.unwrap_or_default(),
            },
        };
        Ok(Change {
            agent,
            value,
            base_version,
        })
    }
}

/// `GET /api/logins`: which logins Core holds, never their values.
pub async fn index() -> laravel::Result<Json<Vec<LoginInfo>>> {
    Ok(Json(logins::list().await?))
}

/// `PUT /api/logins/{agent}`: the owner stores a login.
pub async fn update(
    Authenticated(device): Authenticated<Device>,
    Params(agent): Params<String>,
    Valid(input): Valid<NewLogin>,
) -> laravel::Result<Json<LoginVersion>> {
    let version = logins::store(input.into_change(agent, None)?, &device).await?;
    Ok(Json(LoginVersion { version }))
}

/// `DELETE /api/logins/{agent}`.
pub async fn destroy(Params(agent): Params<String>) -> laravel::Result<StatusCode> {
    logins::delete(&agent).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `PUT /api/runner/logins/{agent}`: a machine stores a login it made, or a refreshed copy.
pub async fn runner_update(
    Authenticated(device): Authenticated<Device>,
    Params(agent): Params<String>,
    Valid(input): Valid<NewLogin>,
) -> laravel::Result<Json<LoginVersion>> {
    let base = input.base_version;
    let version = logins::store(input.into_change(agent, base)?, &device).await?;
    Ok(Json(LoginVersion { version }))
}
