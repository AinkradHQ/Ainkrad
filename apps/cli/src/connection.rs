//! The connection `connect` saves (`~/.config/ainkrad/cli.json`, 0600), and calls to Core with it.

use std::fs;
use std::io::Write;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

use ainkrad_runner::join::Core;
use ainkrad_runner::{Error, Result};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Serialize, Deserialize)]
pub struct Connection {
    pub core_url: String,
    pub core_name: String,
    pub device_id: String,
    pub token: String,
}

/// `$AINKRAD_CLI_CONFIG`, or `cli.json` in `$XDG_CONFIG_HOME/ainkrad` or `~/.config/ainkrad`.
pub fn path() -> Result<PathBuf> {
    if let Some(path) = std::env::var_os("AINKRAD_CLI_CONFIG") {
        return Ok(PathBuf::from(path));
    }
    let base = match std::env::var_os("XDG_CONFIG_HOME") {
        Some(dir) => PathBuf::from(dir),
        None => PathBuf::from(std::env::var_os("HOME").ok_or(Error::NoHome)?).join(".config"),
    };
    Ok(base.join("ainkrad").join("cli.json"))
}

fn io(path: &Path) -> impl FnOnce(std::io::Error) -> Error + '_ {
    move |source| Error::Io {
        path: path.to_owned(),
        source,
    }
}

impl Connection {
    pub fn load() -> Result<Self> {
        let path = path()?;
        let text = match fs::read_to_string(&path) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Err(Error::NotConnected),
            other => other.map_err(io(&path))?,
        };
        serde_json::from_str(&text).map_err(|_| {
            Error::Cli(format!(
                "{} isn't readable; run ainkrad connect again",
                path.display()
            ))
        })
    }

    pub fn save(&self) -> Result<()> {
        let path = path()?;
        if let Some(dir) = path.parent() {
            fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(dir)
                .map_err(io(dir))?;
        }
        let text = serde_json::to_string_pretty(self).unwrap_or_default();
        fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&path)
            .and_then(|mut file| file.write_all(text.as_bytes()))
            .map_err(io(&path))
    }

    /// Forgets the Core here.
    pub fn forget() -> Result<()> {
        let file = path()?;
        fs::remove_file(&file).map_err(io(&file))
    }

    pub fn get<T: DeserializeOwned>(&self, path: &str) -> Result<T> {
        self.send("GET", path, None)
    }

    pub fn send<T: DeserializeOwned>(
        &self,
        method: &str,
        path: &str,
        body: Option<&Value>,
    ) -> Result<T> {
        Core::new(&self.core_url)
            .call(method, path, Some(&self.token), body)
            .map_err(removed)
    }

    /// A call whose answer isn't needed.
    pub fn request(&self, method: &str, path: &str, body: Option<&Value>) -> Result<()> {
        self.send::<Option<Value>>(method, path, body).map(drop)
    }
}

/// A refused token means this computer was removed from Core: say how to connect again.
fn removed(error: Error) -> Error {
    match error {
        Error::Unauthenticated(_) => Error::Unauthenticated(
            "This computer was removed from Core. Connect again: ainkrad connect <url> --code XXXX-XXXX"
                .into(),
        ),
        other => other,
    }
}
