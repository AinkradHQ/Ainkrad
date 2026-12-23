//! OpenCode: its integrations (the providers it can use), read from the OpenCode installed here,
//! for the app's provider list; and its sign-ins, which OpenCode 2 keeps in its own database.
//! A sign-in is kept on Core as an export of them ([`CREDENTIALS`]): loaded into each session's
//! database when its login folder is written, and read back when the session ends, so a refreshed
//! token goes back to Core like any refreshed login file.

use std::fs;
use std::path::Path;
use std::process::{Command, Stdio};

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use ainkrad_protocol::api::LoginValue;

use crate::{Error, Result};

/// The export of OpenCode's sign-ins, in the login folder (its `XDG_DATA_HOME`).
pub const CREDENTIALS: &str = "opencode/credentials.json";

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

/// A browser sign-in of a provider, with the answers its form needs.
#[derive(Debug, Serialize, PartialEq, Eq)]
pub struct Method {
    /// OpenCode's id for the method (`device`).
    pub id: String,
    /// What it is called (`OpenCode Console account`).
    pub label: String,
    /// `key=value` answers to its form's required choices: the first choice of each
    /// (GitHub Copilot's `deploymentType=github.com`).
    pub answers: Vec<String>,
}

/// Asks the OpenCode on this computer for its integrations, over an empty data folder, so nothing
/// of the person's own OpenCode is read.
pub fn integrations() -> Result<Vec<Integration>> {
    let home = std::env::temp_dir().join(format!("ainkrad-opencode-{}", std::process::id()));
    let listed = api(&home, "GET", "/api/integration", None);
    let _ = fs::remove_dir_all(&home);
    parse(&listed?)
}

/// One request to OpenCode's API, on a private server (`--standalone`) over `home`.
fn api(home: &Path, method: &str, path: &str, body: Option<&str>) -> Result<Vec<u8>> {
    let mut command = Command::new("opencode");
    command.args(["api", method, path, "--standalone"]);
    if let Some(body) = body {
        command.args(["-d", body]);
    }
    let output = command
        .env("XDG_DATA_HOME", home)
        .env("PATH", crate::tools::path())
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .map_err(|_| {
            Error::Login(
                "OpenCode isn't installed on this computer: install it to pick a provider, or \
                 use an OpenCode API key."
                    .into(),
            )
        })?;
    if !output.status.success() {
        return Err(Error::Login(format!(
            "OpenCode didn't answer {method} {path} ({}).",
            output.status
        )));
    }
    Ok(output.stdout)
}

/// The sign-ins in `home`'s database, as the `data` list OpenCode gives.
fn listed(home: &Path) -> Result<Vec<Value>> {
    let answer: Value = serde_json::from_slice(&api(home, "GET", "/api/credential", None)?)
        .map_err(|e| Error::Login(format!("OpenCode's sign-ins didn't read: {e}")))?;
    Ok(answer["data"].as_array().cloned().unwrap_or_default())
}

/// Writes `home`'s sign-ins to [`CREDENTIALS`] (0600), the same bytes for the same sign-ins.
pub(crate) fn export(home: &Path) -> Result<()> {
    let all = listed(home)?;
    let bytes = serde_json::to_vec(&all).map_err(|e| Error::Login(e.to_string()))?;
    let file = home.join(CREDENTIALS);
    super::private(&file, &bytes).map_err(|source| Error::Io { path: file, source })
}

/// Makes `home`'s database hold exactly the sign-ins in [`CREDENTIALS`]: another account's are
/// removed first.
// ponytail: one `opencode api` per request (about 1.5 s each, a few per session start); one
// long-lived `opencode serve` if starts feel slow.
pub(crate) fn import(home: &Path) -> Result<()> {
    let file = home.join(CREDENTIALS);
    let wanted: Vec<Value> =
        serde_json::from_slice(&fs::read(&file).map_err(|source| Error::Io {
            path: file.clone(),
            source,
        })?)
        .map_err(|e| Error::Login(format!("The kept OpenCode sign-in didn't read: {e}")))?;
    for old in listed(home)? {
        if let Some(id) = old["id"].as_str() {
            api(home, "DELETE", &format!("/api/credential/{id}"), None)?;
        }
    }
    for entry in wanted {
        let body = json!({
            "id": entry["id"],
            "integrationID": entry["integrationID"],
            "label": entry["label"],
            "value": entry["value"],
            "activate": entry["active"],
        });
        api(home, "POST", "/api/credential", Some(&body.to_string()))?;
    }
    Ok(())
}

/// What a finished `opencode auth login` left: its sign-ins, exported. None means it didn't sign in.
pub(crate) fn captured(home: &Path) -> Result<LoginValue> {
    export(home)?;
    let bytes = fs::read(home.join(CREDENTIALS)).unwrap_or_default();
    if bytes == b"[]" {
        return Err(Error::Login(
            "OpenCode finished, but holds no sign-in. Try again.".into(),
        ));
    }
    Ok(LoginValue::Subscription {
        env: Default::default(),
        files: [(CREDENTIALS.to_owned(), STANDARD.encode(bytes))].into(),
    })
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
    #[serde(default)]
    form: Vec<Field>,
}

#[derive(Deserialize)]
struct Field {
    key: String,
    #[serde(default)]
    required: bool,
    /// Asked only after another answer: left out (GitHub Enterprise's URL).
    when: Option<Value>,
    #[serde(default)]
    options: Vec<Choice>,
}

#[derive(Deserialize)]
struct Choice {
    value: String,
}

impl RawMethod {
    /// The first choice of each required field asked up front.
    fn answers(&self) -> Vec<String> {
        (self.form.iter())
            .filter(|f| f.required && f.when.is_none())
            .filter_map(|f| Some(format!("{}={}", f.key, f.options.first()?.value)))
            .collect()
    }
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
                        answers: m.answers(),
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
          {"id":"github-copilot","name":"GitHub Copilot","methods":[{"type":"env","names":["GITHUB_TOKEN"]},{"id":"device","type":"oauth","label":"Login with GitHub Copilot","form":[{"key":"deploymentType","required":true,"type":"string","options":[{"value":"github.com","label":"GitHub.com"},{"value":"enterprise","label":"GitHub Enterprise"}]},{"key":"enterpriseUrl","required":true,"when":[{"key":"deploymentType","value":"enterprise"}],"type":"string"}]}]},
          {"id":"vault","name":"Vault","methods":[{"type":"external","id":"x"}]}
        ]}"#;
        let list = parse(json).unwrap();
        assert_eq!(list.len(), 3);
        assert_eq!(list[2].browser[0].answers, ["deploymentType=github.com"]);
        assert_eq!(list[0].env, ["ANTHROPIC_API_KEY"]);
        assert!(list[0].browser.is_empty());
        assert_eq!(
            list[1].browser,
            [Method {
                id: "device".into(),
                label: "OpenCode Console account".into(),
                answers: vec![],
            }]
        );
        assert!(parse(b"not json").is_err());
    }

    /// Needs OpenCode installed: `ak test runner real_opencode -- --ignored`.
    #[test]
    #[ignore = "runs the real OpenCode"]
    fn real_opencode_keeps_exactly_the_imported_sign_in() {
        let home = tempfile::tempdir().unwrap();
        let made_up = |id: &str| {
            json!([{ "id": id, "integrationID": "anthropic", "label": "made up", "active": true,
                "value": { "type": "oauth", "methodID": "device", "refresh": "made-up-refresh-0000",
                    "access": "made-up-access-0000", "expires": 4_102_444_800_000_u64 } }])
        };
        fs::create_dir_all(home.path().join("opencode")).unwrap();
        for id in ["cred_madeup1", "cred_madeup2"] {
            fs::write(home.path().join(CREDENTIALS), made_up(id).to_string()).unwrap();
            import(home.path()).unwrap();
        }
        export(home.path()).unwrap();
        let kept: Value =
            serde_json::from_slice(&fs::read(home.path().join(CREDENTIALS)).unwrap()).unwrap();
        assert_eq!(
            kept,
            made_up("cred_madeup2"),
            "the first account's sign-in is gone"
        );
    }
}
