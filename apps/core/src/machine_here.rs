//! The server Core runs on, as a machine: Core leaves a one-time ticket (its address and a
//! machine code) in `MACHINE_HERE_FILE`. `ainkrad core install` set up a root systemd path unit
//! that joins the server as its own `ainkrad-machine` user when the ticket appears
//! (`ainkrad core machine-here`), so a session there can't read Core's key or database.

use std::fs;
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::path::PathBuf;

use ainkrad_protocol::api::MachineTicket;

use crate::config::core::Core;
use crate::models::Kind;
use crate::pairing;

/// The ticket's file, when this Core's server is set up to join: the setting is there, and so is
/// its folder.
pub fn file() -> Option<PathBuf> {
    let path = PathBuf::from(&laravel::config().section::<Core>().machine_here_file);
    // An empty setting has no parent either.
    path.parent()
        .is_some_and(|dir| dir.is_dir())
        .then_some(path)
}

/// Leaves a fresh ticket for the join service. False when this server isn't set up for it.
pub async fn request(asked_by: String) -> laravel::Result<bool> {
    let Some(path) = file() else { return Ok(false) };
    let (code, _) = pairing::issue_code(Kind::Runner, Some(asked_by)).await?;
    let ticket = MachineTicket {
        core: pairing::core_url(),
        code,
    };
    let json = serde_json::to_vec(&ticket).map_err(failed)?;
    // Written whole, then moved into place: the path unit fires on the rename, never on half a file.
    let temp = path.with_extension("tmp");
    let mut out = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&temp)
        .map_err(failed)?;
    out.write_all(&json).map_err(failed)?;
    drop(out);
    fs::rename(&temp, &path).map_err(failed)?;
    Ok(true)
}

fn failed(error: impl std::fmt::Display) -> laravel::Error {
    laravel::Error::msg(format!("Couldn't leave the machine ticket: {error}"))
}
