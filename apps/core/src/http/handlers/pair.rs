use ainkrad_protocol::api;
use laravel::auth::Authenticated;
use laravel::prelude::*;

use crate::models::{Device, Kind};
use crate::pairing;

#[laravel::input]
#[validate(anyone)]
pub struct Claim {
    #[validate(required, max_length(20))]
    code: String,
    #[validate(required, max_length(100))]
    name: String,
    kind: Kind,
    #[validate(required, max_length(50))]
    platform: String,
}

/// `POST /api/pair/claim`: open, throttled. Trades a code for a token, shown this once.
pub async fn claim(Valid(input): Valid<Claim>) -> laravel::Result<Json<api::Paired>> {
    let (device, token) =
        pairing::claim(&input.code, input.kind, &input.name, &input.platform).await?;
    Ok(Json(api::Paired {
        token,
        device: device.to_api(),
    }))
}

#[laravel::input]
#[validate(authenticated)]
pub struct NewCode {
    kind: Kind,
}

/// `POST /api/pair/codes`: a code for a new app or machine.
pub async fn store(
    Authenticated(device): Authenticated<Device>,
    Valid(input): Valid<NewCode>,
) -> laravel::Result<Json<api::PairCode>> {
    let (code, expires_at) = pairing::issue_code(input.kind, Some(device.id)).await?;
    let install = (input.kind == Kind::Runner).then(|| pairing::install_line(&code));
    Ok(Json(api::PairCode {
        code,
        expires_at,
        install,
    }))
}
