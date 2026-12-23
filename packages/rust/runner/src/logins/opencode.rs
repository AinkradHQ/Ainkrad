//! OpenCode's integrations (the providers it can use), read from the OpenCode installed here, for
//! the app's provider list. Each takes an API key from its own variable; some also sign in with
//! the browser.

use std::process::{Command, Stdio};

use serde::{Deserialize, Serialize};

use crate::{Error, Result};

/// One provider, as the app lists it.
#[derive(Debug, Serialize, PartialEq, Eq)]
pub struct Integration {
    /// OpenCode's id for it (`anthropic`).
    pub id: String,
    /// Its name (`Anthropic`).
    pub name: String,
    /// The variables it reads its API key from, the first one preferred.
    pub env: Vec<String>,
    /// Its browser sign-ins.
    pub browser: Vec<Method>,
}

/// A browser sign-in of a provider.
#[derive(Debug, Serialize, PartialEq, Eq)]
pub struct Method {
    /// OpenCode's id for the method (`device`).
    pub id: String,
    /// What it is called (`OpenCode Console account`).
    pub label: String,
}

/// Asks the OpenCode on this computer for its integrations. It runs on a private server
/// (`--standalone`) over an empty data folder, so nothing of the person's own OpenCode is read.
pub fn integrations() -> Result<Vec<Integration>> {
    let home = std::env::temp_dir().join(format!("ainkrad-opencode-{}", std::process::id()));
    let output = Command::new("opencode")
        .args(["api", "GET", "/api/integration", "--standalone"])
        .env("XDG_DATA_HOME", &home)
        .env("PATH", crate::tools::path())
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output();
    let _ = std::fs::remove_dir_all(&home);
    let output = output.map_err(|_| {
        Error::Login(
            "OpenCode isn't installed on this computer: install it to pick a provider, or use an \
             OpenCode API key."
                .into(),
        )
    })?;
    if !output.status.success() {
        return Err(Error::Login(format!(
            "OpenCode didn't list its providers ({}).",
            output.status
        )));
    }
    parse(&output.stdout)
}

#[derive(Deserialize)]
struct List {
    data: Vec<Raw>,
}

#[derive(Deserialize)]
struct Raw {
    id: String,
    name: String,
    #[serde(default)]
    methods: Vec<RawMethod>,
}

#[derive(Deserialize)]
struct RawMethod {
    #[serde(rename = "type")]
    kind: String,
    id: Option<String>,
    label: Option<String>,
    #[serde(default)]
    names: Vec<String>,
}

/// OpenCode's list, keeping the providers a key or a browser sign-in can reach.
fn parse(json: &[u8]) -> Result<Vec<Integration>> {
    let list: List = serde_json::from_slice(json)
        .map_err(|e| Error::Login(format!("OpenCode's provider list didn't read: {e}")))?;
    Ok(list
        .data
        .into_iter()
        .map(|raw| Integration {
            env: (raw.methods.iter())
                .filter(|m| m.kind == "env")
                .flat_map(|m| m.names.clone())
                .collect(),
            browser: (raw.methods.iter())
                .filter(|m| m.kind == "oauth")
                .filter_map(|m| {
                    let id = m.id.clone()?;
                    Some(Method {
                        label: m.label.clone().unwrap_or_else(|| id.clone()),
                        id,
                    })
                })
                .collect(),
            id: raw.id,
            name: raw.name,
        })
        .filter(|i| !i.env.is_empty() || !i.browser.is_empty())
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_keys_and_browser_sign_ins_and_skips_the_rest() {
        // OpenCode 2.2's shape, cut down.
        let json = br#"{"data":[
          {"id":"anthropic","name":"Anthropic","methods":[{"type":"key"},{"type":"env","names":["ANTHROPIC_API_KEY"]}],"connections":[]},
          {"id":"opencode","name":"OpenCode Console","methods":[{"type":"key","label":"API key (service account)"},{"type":"env","names":["OPENCODE_API_KEY"]},{"id":"device","type":"oauth","label":"OpenCode Console account","form":[]}]},
          {"id":"vault","name":"Vault","methods":[{"type":"external","id":"x"}]}
        ]}"#;
        let list = parse(json).unwrap();
        assert_eq!(list.len(), 2);
        assert_eq!(list[0].env, ["ANTHROPIC_API_KEY"]);
        assert!(list[0].browser.is_empty());
        assert_eq!(
            list[1].browser,
            [Method {
                id: "device".into(),
                label: "OpenCode Console account".into()
            }]
        );
        assert!(parse(b"not json").is_err());
    }
}
