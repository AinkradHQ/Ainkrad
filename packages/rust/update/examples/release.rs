//! The release key and `latest.json`, for the release job on the owner's Mac.
//!
//! - `release key <file>`: makes a new release key. The private half goes to `<file>` (mode 600,
//!   never overwritten); the public half is printed, for `src/release-key.pub`.
//! - `release sign <key file> <version> <SHA256SUMS> <notes file>`: writes `latest.json` and
//!   `latest.json.sig` here, and checks them against the built-in key, so a release signed with the
//!   wrong key fails here and not on every computer that tries to update.
//! - `release build-number <version>`: the Mac app's build number for `version`, always higher for
//!   a newer version, which is how Sparkle tells which build is newer.
//! - `release appcast <key file> <version> <archive> <url> <notes file>`: writes `appcast.xml` here,
//!   Sparkle's feed with the one release: `<archive>`'s size and ed25519 signature, downloaded from
//!   `<url>`.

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
        ["build-number", version] => build_number(version).map(|n| println!("{n}")),
        ["appcast", key, version, archive, url, notes] => appcast(key, version, archive, url, notes),
        _ => Err("usage: release key <file> | sign <key file> <version> <SHA256SUMS> <notes file> | build-number <version> | appcast <key file> <version> <archive> <url> <notes file>".into()),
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

/// `major * 1_000_000 + minor * 1_000 + patch`: 0.2.1 is 2001.
fn build_number(version: &str) -> Result<u64, String> {
    let parts: Vec<u64> = version
        .split('.')
        .map(str::parse)
        .collect::<Result<_, _>>()
        .map_err(|_| format!("{version} isn't major.minor.patch"))?;
    match parts[..] {
        [major, minor, patch] if minor < 1000 && patch < 1000 => {
            Ok(major * 1_000_000 + minor * 1_000 + patch)
        }
        _ => Err(format!("{version} isn't major.minor.patch")),
    }
}

fn appcast(key: &str, version: &str, archive: &str, url: &str, notes: &str) -> Result<(), String> {
    let bytes = fs::read(archive).map_err(|e| format!("{archive}: {e}"))?;
    let key = fs::read_to_string(key).map_err(|e| format!("{key}: {e}"))?;
    let signature = sign(&key, &bytes).map_err(|e| e.to_string())?;
    let notes = fs::read_to_string(notes).map_err(|e| format!("{notes}: {e}"))?;
    // A CDATA section can't hold its own end marker: split it across two.
    let notes = notes.trim().replace("]]>", "]]]]><![CDATA[>");
    let build = build_number(version)?;
    let xml = format!(
        r#"<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Ainkrad</title>
    <item>
      <title>{version}</title>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description><![CDATA[{notes}]]></description>
      <enclosure url="{url}" length="{length}" type="application/octet-stream" sparkle:edSignature="{signature}"/>
    </item>
  </channel>
</rss>
"#,
        length = bytes.len(),
    );
    fs::write("appcast.xml", xml).map_err(|e| format!("appcast.xml: {e}"))?;
    println!("appcast.xml: {version} (build {build}), signed");
    Ok(())
}
