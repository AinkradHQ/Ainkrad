//! Who talks to Core: `devices`, `device add|remove` and `machine add|remove`.

use ainkrad_protocol::api::{Device, DeviceKind, PairCode};
use ainkrad_runner::{Error, Result};
use serde_json::json;

use crate::connection::Connection;
use crate::lookup::named;
use crate::output::{show, table};

/// `ainkrad devices`: apps and laptops connected to Core.
pub fn list(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let devices: Vec<Device> = connection.get("/api/devices")?;
    let apps: Vec<&Device> = devices
        .iter()
        .filter(|d| d.kind == DeviceKind::App)
        .collect();
    show(json, &apps, |apps| {
        let rows = apps.iter().map(|d| {
            let this = if d.id.to_string() == connection.device_id {
                " (this computer)"
            } else {
                ""
            };
            vec![
                format!("{}{this}", d.name),
                d.platform.clone(),
                d.last_seen_at.map_or("-".into(), |at| at.to_string()),
            ]
        });
        table(&["NAME", "PLATFORM", "LAST SEEN"], rows)
    });
    Ok(())
}

/// `ainkrad device add` / `ainkrad machine add`: a one-time code, and how to use it.
pub fn add(kind: DeviceKind, json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let code: PairCode =
        connection.send("POST", "/api/pair/codes", Some(&json!({ "kind": kind })))?;
    show(json, &code, |code| {
        let how = match (&code.install, &kind) {
            (Some(install), DeviceKind::Runner) => format!("On the new machine, run:\n  {install}"),
            (None, DeviceKind::Runner) => format!(
                "On the new machine, run:\n  ainkrad machine join {} --code {}",
                connection.core_url, code.code
            ),
            _ => format!(
                "On the other computer, run:\n  ainkrad connect {} --code {}\nOr enter the code in the app.",
                connection.core_url, code.code
            ),
        };
        vec![
            format!("Code {} (works once, for 10 minutes).", code.code),
            how,
        ]
    });
    Ok(())
}

/// `ainkrad device remove <name>` / `ainkrad machine remove <name>`: revokes its token.
pub fn remove(kind: DeviceKind, wanted: &str) -> Result<()> {
    let connection = Connection::load()?;
    let devices: Vec<Device> = connection.get("/api/devices")?;
    let (noun, list) = match kind {
        DeviceKind::Runner => ("machine", "machines"),
        _ => ("device", "devices"),
    };
    let of_kind: Vec<Device> = devices.into_iter().filter(|d| d.kind == kind).collect();
    let device = named(&of_kind, wanted, |d| (&d.name, d.id.to_string()))
        .ok_or_else(|| Error::Cli(format!("No {noun} named `{wanted}`. See: ainkrad {list}")))?;
    if device.id.to_string() == connection.device_id {
        return Err(Error::Cli(
            "That is this computer. To forget this Core here: ainkrad disconnect".into(),
        ));
    }
    connection.request("DELETE", &format!("/api/devices/{}", device.id), None)?;
    println!("Removed {}. Its token no longer works.", device.name);
    Ok(())
}
