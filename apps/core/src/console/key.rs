//! `key:check`: whether Core's key opens what the database keeps encrypted.

use laravel::console::{Console, command};

use crate::secrets;

/// Check that the stored logins, SSH keys and host passwords open with this Core's APP_KEY.
#[command("key:check")]
async fn check(console: &mut Console) -> laravel::Result<u8> {
    Ok(u8::from(!report(console).await?))
}

/// Says how many of each kind open; whether all of them do.
pub(super) async fn report(console: &mut Console) -> laravel::Result<bool> {
    let kinds = secrets::check().await?;
    console.table(
        ["Encrypted with APP_KEY", "Stored", "Readable"],
        (kinds.iter()).map(|k| {
            [
                k.what.to_owned(),
                k.stored.to_string(),
                k.opened.to_string(),
            ]
        }),
    );
    let locked: usize = kinds.iter().map(|kind| kind.stored - kind.opened).sum();
    if locked > 0 {
        console.error(format!(
            "{locked} can't be read with this Core's key: they were stored by a Core with another APP_KEY. Bring that key over (on a server: sudo ainkrad core key:import <file>), or enter them again."
        ));
    }
    Ok(locked == 0)
}
