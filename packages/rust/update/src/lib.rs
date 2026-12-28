//! The release manifest, `latest.json`, and its detached signature, `latest.json.sig`.
//!
//! Every release publishes both. The manifest names the version, the API it speaks and the
//! SHA-256 of every file; the signature is ed25519 over the manifest's exact bytes, made with the
//! owner's release key. Core, machines and the Mac app check it against [`RELEASE_KEY`], built into
//! every binary, before they install anything: a manifest or file that fails is never installed.
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

use std::collections::BTreeMap;

use aws_lc_rs::digest::{SHA256, digest};
use aws_lc_rs::signature::{ED25519, Ed25519KeyPair, KeyPair, UnparsedPublicKey};
use base64::Engine;
use base64::engine::general_purpose::STANDARD as B64;
use serde::{Deserialize, Serialize};

/// The public half of the release key (ed25519, base64). The private half stays on the owner's Mac.
pub const RELEASE_KEY: &str = include_str!("release-key.pub");

/// What a release holds.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Manifest {
    /// Like `0.1.1`.
    pub version: String,
    /// The API version Core and its machines and apps speak (`ainkrad_protocol::API`).
    pub api: u32,
    /// What changed, as the release notes say it.
    #[serde(default)]
    pub notes: String,
    /// File name → SHA-256, lowercase hex.
    pub files: BTreeMap<String, String>,
}

/// Why a manifest or file was refused.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// The signature doesn't match the manifest and the release key.
    #[error("the release isn't signed with Ainkrad's release key")]
    Signature,
    /// The manifest isn't the JSON a release holds.
    #[error("the release manifest can't be read: {0}")]
    Manifest(#[from] serde_json::Error),
    /// The manifest doesn't list the file.
    #[error("{0} isn't part of this release")]
    Unlisted(String),
    /// The file's bytes aren't the ones the manifest lists.
    #[error("{0} isn't the file this release signed")]
    Changed(String),
    /// A key that can't be used.
    #[error("the key can't be read")]
    Key,
}

impl Manifest {
    /// The manifest in `json`, once `signature` (base64) checks out against the built-in key.
    pub fn verify(json: &[u8], signature: &str) -> Result<Self, Error> {
        Self::verify_with(RELEASE_KEY, json, signature)
    }

    /// As [`Manifest::verify`], against `public_key` (base64).
    pub fn verify_with(public_key: &str, json: &[u8], signature: &str) -> Result<Self, Error> {
        let key = B64.decode(public_key.trim()).map_err(|_| Error::Key)?;
        let signature = B64.decode(signature.trim()).map_err(|_| Error::Signature)?;
        UnparsedPublicKey::new(&ED25519, key)
            .verify(json, &signature)
            .map_err(|_| Error::Signature)?;
        Ok(serde_json::from_slice(json)?)
    }

    /// Ok when `bytes` are the file the manifest lists as `name`.
    pub fn check(&self, name: &str, bytes: &[u8]) -> Result<(), Error> {
        let want = self
            .files
            .get(name)
            .ok_or_else(|| Error::Unlisted(name.into()))?;
        if sha256(bytes) == *want {
            Ok(())
        } else {
            Err(Error::Changed(name.into()))
        }
    }

    /// True when this release is newer than `current` (both `major.minor.patch`).
    pub fn newer_than(&self, current: &str) -> bool {
        newer(&self.version, current)
    }
}

/// True when `version` is newer than `current` (both `major.minor.patch`); a pre-release
/// (`0.2.0-dev`) is older than its release.
pub fn newer(version: &str, current: &str) -> bool {
    order(version) > order(current)
}

/// `major.minor.patch` as numbers (a missing or odd part counts as 0), then whether it is a
/// release: build metadata after `+` is ignored, anything after `-` makes it a pre-release.
fn order(version: &str) -> ([u64; 3], bool) {
    let version = version.split('+').next().unwrap_or_default();
    let (core, pre) = version
        .split_once('-')
        .map_or((version, false), |(core, _)| (core, true));
    let mut out = [0; 3];
    for (slot, part) in out.iter_mut().zip(core.split('.')) {
        *slot = part.parse().unwrap_or(0);
    }
    (out, !pre)
}

/// SHA-256 of `bytes`, lowercase hex, as `sha256sum` writes it.
pub fn sha256(bytes: &[u8]) -> String {
    digest(&SHA256, bytes)
        .as_ref()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

/// A new release key: its private half (PKCS#8, base64) and its public half (base64).
pub fn new_key() -> Result<(String, String), Error> {
    let pkcs8 = Ed25519KeyPair::generate_pkcs8(&aws_lc_rs::rand::SystemRandom::new())
        .map_err(|_| Error::Key)?;
    let pair = Ed25519KeyPair::from_pkcs8(pkcs8.as_ref()).map_err(|_| Error::Key)?;
    Ok((
        B64.encode(pkcs8.as_ref()),
        B64.encode(pair.public_key().as_ref()),
    ))
}

/// The signature (base64) of `json` with the private key `pkcs8` (base64).
pub fn sign(pkcs8: &str, json: &[u8]) -> Result<String, Error> {
    let der = B64.decode(pkcs8.trim()).map_err(|_| Error::Key)?;
    let pair = Ed25519KeyPair::from_pkcs8(&der).map_err(|_| Error::Key)?;
    Ok(B64.encode(pair.sign(json).as_ref()))
}

/// The manifest for `version` from a `sha256sum` listing (`<hex>  <name>` per line).
pub fn from_sums(version: &str, api: u32, notes: &str, sums: &str) -> Manifest {
    let files = sums
        .lines()
        .filter_map(|line| line.split_once(char::is_whitespace))
        .map(|(hash, name)| {
            (
                name.trim().trim_start_matches('*').to_owned(),
                hash.to_lowercase(),
            )
        })
        .collect();
    Manifest {
        version: version.into(),
        api,
        notes: notes.trim().into(),
        files,
    }
}

#[cfg(test)]
mod tests;
