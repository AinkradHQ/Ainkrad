//! OpenCode: its integrations (the providers it can use), read from the OpenCode installed here,
//! for the app's provider list; and its sign-ins, which OpenCode 2 keeps in its own database.
//! A sign-in is kept on Core as an export of them ([`CREDENTIALS`]): loaded into each session's
//! database when its login folder is written, and read back when the session ends, so a refreshed
//! token goes back to Core like any refreshed login file.

use std::fs;
use std::io::{BufRead, BufReader};
use std::os::unix::fs::DirBuilderExt;
use std::path::Path;
use std::process::{Child, ChildStdout, Command, Stdio};
use std::time::Duration;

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

/// Asks the OpenCode on this computer for its integrations, over an empty data folder of its
/// own, so nothing of the person's own OpenCode is read.
pub fn integrations() -> Result<Vec<Integration>> {
    let home = std::env::temp_dir().join(format!("ainkrad-opencode-{}", secret()?));
    // Made here, empty and private: `create` fails on anything already at that path.
    fs::DirBuilder::new()
        .mode(0o700)
        .create(&home)
        .map_err(|source| Error::Io {
            path: home.clone(),
            source,
        })?;
    let listed = Server::start("opencode", &home)
        .and_then(|server| server.call("GET", "/api/integration", None));
    let _ = fs::remove_dir_all(&home);
    parse(listed?)
}

/// A private OpenCode server (`program`, as the login command names it) over `home` (its
/// `XDG_DATA_HOME`) for one job's requests: on
/// 127.0.0.1, a port and a password of its own, so sign-ins travel only in its requests, never
/// on a command line other users can list. It stops when dropped.
struct Server {
    child: Child,
    url: String,
    authorization: String,
    agent: ureq::Agent,
    // Held open: the server lives while its stdin does, and its stdout stays drained.
    _stdout: BufReader<ChildStdout>,
}

impl Server {
    fn start(program: &str, home: &Path) -> Result<Self> {
        let password = secret()?;
        let mut child = Command::new(program)
            .args(["serve", "--stdio", "--hostname", "127.0.0.1", "--port", "0"])
            .env("XDG_DATA_HOME", home)
            .env("OPENCODE_SERVER_PASSWORD", &password)
            .env("PATH", crate::tools::path())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|_| {
                Error::Login(
                    "OpenCode isn't installed on this computer: install it to pick a provider, \
                     or use an OpenCode API key."
                        .into(),
                )
            })?;
        // Its first line says where it listens: `{"url":"http://127.0.0.1:59492"}`.
        let mut stdout = BufReader::new(child.stdout.take().ok_or_else(not_started)?);
        let mut line = String::new();
        let url = stdout
            .read_line(&mut line)
            .ok()
            .and_then(|_| serde_json::from_str::<Value>(&line).ok())
            .and_then(|said| said["url"].as_str().map(str::to_owned));
        let Some(url) = url else {
            let _ = child.kill();
            let _ = child.wait();
            return Err(not_started());
        };
        Ok(Self {
            child,
            url,
            authorization: format!("Basic {}", STANDARD.encode(format!("opencode:{password}"))),
            agent: ureq::Agent::config_builder()
                .http_status_as_error(false)
                .timeout_global(Some(Duration::from_secs(30)))
                .build()
                .into(),
            _stdout: stdout,
        })
    }

    /// One request; its JSON answer (`null` for an empty one).
    fn call(&self, method: &str, path: &str, body: Option<&Value>) -> Result<Value> {
        let uri = format!("{}{path}", self.url);
        let auth = self.authorization.as_str();
        let sent = match (method, body) {
            ("GET", _) => self.agent.get(&uri).header("authorization", auth).call(),
            ("DELETE", _) => self.agent.delete(&uri).header("authorization", auth).call(),
            (_, Some(body)) => self
                .agent
                .post(&uri)
                .header("authorization", auth)
                .send_json(body),
            (_, None) => self
                .agent
                .post(&uri)
                .header("authorization", auth)
                .send_empty(),
        };
        let failed =
            |why: String| Error::Login(format!("OpenCode didn't answer {method} {path}: {why}"));
        let mut response = sent.map_err(|e| failed(e.to_string()))?;
        let text = (response.body_mut().read_to_string()).map_err(|e| failed(e.to_string()))?;
        if !response.status().is_success() {
            return Err(failed(response.status().to_string()));
        }
        Ok(serde_json::from_str(&text).unwrap_or(Value::Null))
    }

    /// The sign-ins in its database, as the `data` list OpenCode gives.
    fn sign_ins(&self) -> Result<Vec<Value>> {
        let answer = self.call("GET", "/api/credential", None)?;
        Ok(answer["data"].as_array().cloned().unwrap_or_default())
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn not_started() -> Error {
    Error::Login("OpenCode's server didn't start.".into())
}

/// 24 random bytes as letters and digits: a password, or a name no one can guess.
fn secret() -> Result<String> {
    let mut bytes = [0u8; 24];
    aws_lc_rs::rand::fill(&mut bytes)
        .map_err(|_| Error::Login("No randomness for a password.".into()))?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}

/// Writes `home`'s sign-ins to [`CREDENTIALS`] (0600), the same bytes for the same sign-ins.
/// Whether there is any: an empty export is never a refresh worth sending.
pub(crate) fn export(program: &str, home: &Path) -> Result<bool> {
    let all = Server::start(program, home)?.sign_ins()?;
    let bytes = serde_json::to_vec(&all).map_err(|e| Error::Login(e.to_string()))?;
    let file = home.join(CREDENTIALS);
    super::private(&file, &bytes).map_err(|source| Error::Io { path: file, source })?;
    Ok(!all.is_empty())
}

/// Makes `home`'s database hold exactly the sign-ins in [`CREDENTIALS`]: another account's are
/// removed first. An error means it may hold none of them.
pub(crate) fn import(program: &str, home: &Path) -> Result<()> {
    let file = home.join(CREDENTIALS);
    let wanted: Vec<Value> =
        serde_json::from_slice(&fs::read(&file).map_err(|source| Error::Io {
            path: file.clone(),
            source,
        })?)
        .map_err(|e| Error::Login(format!("The kept OpenCode sign-in didn't read: {e}")))?;
    let server = Server::start(program, home)?;
    for old in server.sign_ins()? {
        if let Some(id) = old["id"].as_str() {
            server.call("DELETE", &format!("/api/credential/{id}"), None)?;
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
        server.call("POST", "/api/credential", Some(&body))?;
    }
    Ok(())
}

/// What a finished `opencode auth login` left: its sign-ins, exported.
pub(crate) fn captured(program: &str, home: &Path) -> Result<LoginValue> {
    if !export(program, home)? {
        return Err(Error::Login(
            "OpenCode finished, but holds no sign-in. Try again.".into(),
        ));
    }
    let bytes = fs::read(home.join(CREDENTIALS)).unwrap_or_default();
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
fn parse(json: Value) -> Result<Vec<Integration>> {
    let list: List = serde_json::from_value(json)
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
        let list = parse(serde_json::from_slice(json).unwrap()).unwrap();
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
        assert!(parse(json!({ "data": "not a list" })).is_err());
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
            import("opencode", home.path()).unwrap();
        }
        export("opencode", home.path()).unwrap();
        let kept: Value =
            serde_json::from_slice(&fs::read(home.path().join(CREDENTIALS)).unwrap()).unwrap();
        assert_eq!(
            kept,
            made_up("cred_madeup2"),
            "the first account's sign-in is gone"
        );
    }
}
