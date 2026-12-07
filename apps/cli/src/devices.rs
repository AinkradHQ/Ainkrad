//! Who talks to Core (E4-4): `devices`, `device add/remove`, `machine add/remove`, `disconnect`,
//! and the debugging commands `events` and `api`.

use ainkrad_protocol::api::{Device, DeviceKind, Event, PairCode};
use ainkrad_runner::{Error, Result};
use serde_json::{Value, json};

use crate::app::{Connection, path, show, table};

/// `ainkrad devices`: apps and laptops connected to Core.
pub fn devices(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let devices: Vec<Device> = connection.get("/api/devices")?;
    let apps: Vec<&Device> = devices
        .iter()
        .filter(|d| d.kind == DeviceKind::App)
        .collect();
    show(json, &apps, |apps| {
        let mut rows = vec![["NAME", "PLATFORM", "LAST SEEN"].map(String::from).to_vec()];
        rows.extend(apps.iter().map(|d| {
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
        }));
        table(&rows)
    });
    Ok(())
}

/// `ainkrad device add` / `ainkrad machine add`: a one-time code, and how to use it.
pub fn add(kind: DeviceKind, json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let runner = kind == DeviceKind::Runner;
    let code: PairCode =
        connection.send("POST", "/api/pair/codes", Some(&json!({ "kind": kind })))?;
    show(json, &code, |code| {
        let how = match (&code.install, runner) {
            (Some(install), true) => format!("On the new machine, run:\n  {install}"),
            (None, true) => format!(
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
    let device = devices
        .iter()
        .filter(|d| d.kind == kind)
        .find(|d| d.name.eq_ignore_ascii_case(wanted) || d.id.to_string() == wanted)
        .ok_or_else(|| Error::Cli(format!("No {noun} named `{wanted}`. See: ainkrad {list}")))?;
    if device.id.to_string() == connection.device_id {
        return Err(Error::Cli(
            "That is this computer. To forget this Core here: ainkrad disconnect".into(),
        ));
    }
    let _: Option<Value> =
        connection.send("DELETE", &format!("/api/devices/{}", device.id), None)?;
    println!("Removed {}. Its token no longer works.", device.name);
    Ok(())
}

/// `ainkrad disconnect`: revokes this computer's token and forgets the Core here.
pub fn disconnect() -> Result<()> {
    let connection = Connection::load()?;
    // Already revoked elsewhere: forgetting it here is all that is left.
    match connection.send::<Option<Value>>("DELETE", "/api/me", None) {
        Ok(_) | Err(Error::Unauthenticated(_)) => {}
        Err(error) => return Err(error),
    }
    let file = path()?;
    std::fs::remove_file(&file).map_err(|source| Error::Io { path: file, source })?;
    println!("Disconnected from {}.", connection.core_url);
    Ok(())
}

/// `ainkrad events [--after N]`: the event log from there to now, one JSON object per line.
pub fn events(after: u64) -> Result<()> {
    const PAGE: usize = 100;
    let connection = Connection::load()?;
    let mut after = after;
    loop {
        // Small pages: session events carry whole rows, and a response is capped at 10 MB.
        let events: Vec<Event> =
            connection.get(&format!("/api/events?after={after}&limit={PAGE}"))?;
        for event in &events {
            println!("{}", serde_json::to_string(event).unwrap_or_default());
        }
        match events.last() {
            Some(last) if events.len() == PAGE => after = last.seq.max(0) as u64,
            _ => return Ok(()),
        }
    }
}

/// `ainkrad api <METHOD> <path> [json]`: any API call, printed as JSON.
pub fn api(method: &str, path: &str, body: Option<&str>) -> Result<()> {
    let connection = Connection::load()?;
    let method = method.to_ascii_uppercase();
    if !["GET", "POST", "PUT", "PATCH", "DELETE"].contains(&method.as_str()) {
        return Err(Error::Cli(format!(
            "`{method}` isn't one of GET, POST, PUT, PATCH, DELETE."
        )));
    }
    let path = if path.starts_with("/api/") {
        path.to_owned()
    } else {
        format!("/api/{}", path.trim_start_matches('/'))
    };
    let body = body
        .map(serde_json::from_str::<Value>)
        .transpose()
        .map_err(|e| Error::Cli(format!("The body isn't JSON: {e}")))?;
    let answer: Value = connection.send(&method, &path, body.as_ref())?;
    println!(
        "{}",
        serde_json::to_string_pretty(&answer).unwrap_or_default()
    );
    Ok(())
}
