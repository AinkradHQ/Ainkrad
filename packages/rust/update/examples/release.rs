//! The release key and `latest.json`, for the release job on the owner's Mac.
//!
//! - `release key <file>`: makes a new release key. The private half goes to `<file>` (mode 600,
//!   never overwritten); the public half is printed, for `src/release-key.pub`.
//! - `release sign <key file> <version> <SHA256SUMS> <notes file>`: writes `latest.json` and
//!   `latest.json.sig` here, and checks them against the built-in key, so a release signed with the
//!   wrong key fails here and not on every computer that tries to update.

use std::fs;
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::process::ExitCode;

use ainkrad_update::{Manifest, from_sums, new_key, sign};

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let run = match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["key", file] => key(file),
        ["sign", key, version, sums, notes] => write(key, version, sums, notes),
        _ => Err("usage: release key <file> | release sign <key file> <version> <SHA256SUMS> <notes file>".into()),
    };
    match run {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("release: {message}");
            ExitCode::FAILURE
        }
    }
}

fn key(file: &str) -> Result<(), String> {
    let (private, public) = new_key().map_err(|e| e.to_string())?;
    let mut out = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(file)
        .map_err(|e| format!("{file}: {e}"))?;
    out.write_all(private.as_bytes())
        .map_err(|e| format!("{file}: {e}"))?;
    println!("{public}");
    Ok(())
}

fn write(key: &str, version: &str, sums: &str, notes: &str) -> Result<(), String> {
    let read = |path: &str| fs::read_to_string(path).map_err(|e| format!("{path}: {e}"));
    let manifest = from_sums(version, ainkrad_protocol::API, &read(notes)?, &read(sums)?);
    let json = serde_json::to_vec_pretty(&manifest).map_err(|e| e.to_string())?;
    let signature = sign(&read(key)?, &json).map_err(|e| e.to_string())?;
    Manifest::verify(&json, &signature)
        .map_err(|_| "the key doesn't match the release key built into Ainkrad".to_owned())?;
    fs::write("latest.json", &json).map_err(|e| format!("latest.json: {e}"))?;
    fs::write("latest.json.sig", &signature).map_err(|e| format!("latest.json.sig: {e}"))?;
    println!("latest.json: {} files, signed", manifest.files.len());
    Ok(())
}
