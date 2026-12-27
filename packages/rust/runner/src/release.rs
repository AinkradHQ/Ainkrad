//! Ainkrad's releases: the signed manifest and this computer's build, downloaded and checked
//! against the release key before anything installs them (`ainkrad core update --latest`, a
//! machine's own update).

use ainkrad_update::Manifest;

/// Where releases are downloaded from, as `install.sh` has it.
const RELEASES: &str = "https://github.com/AinkradHQ/Ainkrad/releases/latest/download";

/// The release folder: `AINKRAD_RELEASES` when set (tests, a mirror), else GitHub's latest.
pub fn base() -> String {
    std::env::var("AINKRAD_RELEASES")
        .ok()
        .filter(|url| !url.is_empty())
        .unwrap_or_else(|| RELEASES.to_owned())
}

/// The newest release's manifest, once its signature checks out.
pub fn latest(base: &str) -> Result<Manifest, String> {
    let json = crate::tools::get(&format!("{base}/latest.json"))?;
    let signature = crate::tools::get(&format!("{base}/latest.json.sig"))?;
    let signature =
        String::from_utf8(signature).map_err(|_| ainkrad_update::Error::Signature.to_string())?;
    Manifest::verify(&json, &signature).map_err(|error| error.to_string())
}

/// The file `name` of the release `manifest` describes, refused unless its bytes are the signed ones.
pub fn fetch(base: &str, manifest: &Manifest, name: &str) -> Result<Vec<u8>, String> {
    if !manifest.files.contains_key(name) {
        return Err(ainkrad_update::Error::Unlisted(name.into()).to_string());
    }
    let bytes = crate::tools::get(&format!("{base}/{name}"))?;
    manifest
        .check(name, &bytes)
        .map_err(|error| error.to_string())?;
    Ok(bytes)
}

/// This computer's package, like `ainkrad-linux-x64.tar.gz`; `None` where there is no build.
pub fn asset() -> Option<String> {
    let os = match std::env::consts::OS {
        "macos" => "macos",
        "linux" => "linux",
        _ => return None,
    };
    let arch = match std::env::consts::ARCH {
        "aarch64" => "arm64",
        "x86_64" => "x64",
        _ => return None,
    };
    Some(format!("ainkrad-{os}-{arch}.tar.gz"))
}
