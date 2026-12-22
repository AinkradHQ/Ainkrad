//! Pairing: one-time codes traded for device tokens. Codes and tokens are stored only as
//! SHA-256 hashes, so a database copy opens nothing.

use ainkrad_protocol::ids::DeviceId;
use laravel::db;
use laravel::model::{create, update};
use laravel::prelude::*;
use laravel::str::{Ulid, random};
use laravel::time::Timestamp;
use laravel::validation::InvalidInput;
use sha2::{Digest, Sha256};

use crate::event_log;
use crate::models::{Device, Kind, PairCode};

/// How long a code works.
pub const CODE_MINUTES: i64 = 10;

/// The hex SHA-256 of a code or token, as stored.
pub fn hash(secret: &str) -> String {
    hex::encode(Sha256::digest(secret.as_bytes()))
}

/// A code as typed: case, dashes and spaces don't matter, and the letters people mistake
/// for digits (I, L, O) read as those digits, as Crockford base32 intends.
pub fn normalize(code: &str) -> String {
    code.chars()
        .filter(|c| !matches!(c, '-' | ' '))
        .map(|c| match c.to_ascii_uppercase() {
            'I' | 'L' => '1',
            'O' => '0',
            c => c,
        })
        .collect()
}

/// A new code and when it stops working. `created_by` is the device that asked, or `None`
/// for the first code, made on the Core box with `pair`.
pub async fn issue_code(
    kind: Kind,
    created_by: Option<String>,
) -> laravel::Result<(String, Timestamp)> {
    // A fresh ULID ends in 16 random Crockford base32 characters; 8 of them (40 bits) are
    // plenty for a code that works once, for 10 minutes, behind a 5-a-minute throttle.
    let ulid = Ulid::new().to_string();
    let code = format!("{}-{}", &ulid[18..22], &ulid[22..]);
    let expires_at = laravel::now().timestamp() + CODE_MINUTES.minutes();
    create!(PairCode {
        code_hash: hash(&normalize(&code)),
        kind,
        expires_at,
        created_by
    })
    .await?;
    Ok((code, expires_at))
}

/// Trades a code for a new device and its token, which is returned this once.
///
/// The code is spent by one conditional `UPDATE`, so two claims racing for it can't both win.
/// A code for the other kind is left unspent.
pub async fn claim(
    code: &str,
    kind: Kind,
    name: &str,
    platform: &str,
) -> laravel::Result<(Device, String)> {
    let code_hash = hash(&normalize(code));
    db::transaction(async |_| {
        let now = laravel::now().timestamp();
        let spent = update!(PairCode::query().filter(
            PairCode::code_hash.eq(&code_hash)
                & PairCode::kind.eq(kind)
                & PairCode::used_at.is_null()
                & PairCode::expires_at.gt(now)
        ) {
            used_at: now,
        })
        .await?;
        if spent != 1 {
            return Err(InvalidInput::new()
                .with(
                    "code",
                    "This code doesn't work. Codes work once, for 10 minutes: make a new one.",
                )
                .into());
        }
        let token = format!("{}{}", kind.token_prefix(), random(43));
        let device = create!(Device {
            id: String::from(DeviceId::generate()),
            kind,
            name,
            platform,
            token_hash: hash(&token),
        })
        .await?;
        event_log::append("device.created", &device.id, device.to_api()).await?;
        Ok((device, token))
    })
    .await
}

/// Revokes a device's token. The row stays, so history keeps its name.
pub async fn revoke(device: &mut Device) -> laravel::Result<()> {
    db::transaction(async |_| {
        update!(device {
            revoked_at: laravel::now().timestamp()
        })
        .await?;
        event_log::append("device.revoked", &device.id, device.to_api()).await?;
        Ok(())
    })
    .await?;
    // A removed machine must not keep its live link until it next reconnects.
    laravel::resolve::<crate::hub::Hub>().await?.cut(&device.id);
    crate::terminals::machine_removed(&device.id).await
}

/// Renames a device.
pub async fn rename(device: &mut Device, name: String) -> laravel::Result<()> {
    db::transaction(async |_| {
        update!(device { name }).await?;
        event_log::append("device.updated", &device.id, device.to_api()).await?;
        Ok(())
    })
    .await
}

/// This Core's address, as machines reach it.
pub fn core_url() -> String {
    laravel::config().app.url.trim_end_matches('/').to_owned()
}

/// The link that pairs an app: pasted into it, or opened, it fills in this Core and the code.
pub fn pair_link(code: &str) -> String {
    format!("ainkrad://pair?core={}&code={code}", core_url())
}

/// The one line that installs `ainkrad` on a new computer and joins it to this Core: the script
/// at `/j/{code}` has both filled in.
pub fn install_line(code: &str) -> String {
    format!("curl -fsSL {}/j/{code} | sh", core_url())
}

#[cfg(test)]
mod tests {
    use super::normalize;

    #[test]
    fn codes_read_the_way_people_type_them() {
        assert_eq!(normalize("abcd-1234"), "ABCD1234");
        assert_eq!(normalize(" ABCD 1234 "), "ABCD1234");
        assert_eq!(normalize("oIlL-0000"), "01110000");
    }
}
