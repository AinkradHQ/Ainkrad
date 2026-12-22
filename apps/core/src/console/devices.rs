//! Pairing from the Core box itself: the first code comes from here, so there is no
//! first-run web page and no default password.

use laravel::console::{Console, command};

use crate::models::{Device, Kind};
use crate::pairing;

/// Make a one-time code that pairs an app (or, with --runner, a machine).
#[command("pair")]
async fn pair(
    /// Pair a machine instead of an app.
    #[arg(long)]
    runner: bool,
    console: &mut Console,
) -> laravel::Result<()> {
    let kind = if runner { Kind::Runner } else { Kind::App };
    let (code, _) = pairing::issue_code(kind, None).await?;
    console.line(&code);
    // The code stays the first line: scripts read it with `head -1`.
    if runner {
        console.note("On the machine, run", pairing::install_line(&code));
    } else {
        console.note("Or paste this link in the app", pairing::pair_link(&code));
    }
    console.info(format!(
        "Works once, for {} minutes.",
        pairing::CODE_MINUTES
    ));
    Ok(())
}

/// List paired apps and machines.
#[command("devices")]
async fn devices(console: &mut Console) -> laravel::Result<()> {
    let devices = Device::query()
        .filter(Device::revoked_at.is_null())
        .oldest(Device::created_at)
        .get()
        .await?;
    if devices.is_empty() {
        console.info("Nothing is paired yet. Make a code with: pair");
        return Ok(());
    }
    console.table(
        ["Id", "Name", "Kind", "Platform", "Last seen"],
        devices.iter().map(|device| {
            [
                device.id.clone(),
                device.name.clone(),
                format!("{:?}", device.kind).to_lowercase(),
                device.platform.clone(),
                device
                    .last_seen_at
                    .map_or_else(|| "never".to_owned(), |at| at.to_string()),
            ]
        }),
    );
    Ok(())
}

/// Revoke a device's token. It must pair again to come back.
#[command("revoke")]
async fn revoke(
    /// The device id, from `devices`.
    id: String,
    console: &mut Console,
) -> laravel::Result<u8> {
    let Some(mut device) =
        Device::first_where(Device::id.eq(&id) & Device::revoked_at.is_null()).await?
    else {
        console.error(format!("No paired device `{id}`. See: devices"));
        return Ok(1);
    };
    pairing::revoke(&mut device).await?;
    console.success(format!("Revoked {}.", device.name));
    Ok(0)
}
