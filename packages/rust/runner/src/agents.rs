//! Which configured agents work on this machine. Each probe starts the agent, sends `initialize`,
//! opens a session in `<state>/probe/<agent>`, and stops it. The folder is kept, so an agent that
//! files sessions by folder (Claude Code) files them all under one entry. An agent is ready when that
//! session opens and the agent doesn't say it is logged out within 3 s. The hello carries the
//! result, so the app only offers agents that work and can say why the others don't.

use std::collections::BTreeMap;
use std::path::Path;
use std::time::Duration;

use ainkrad_protocol::api::{AgentInfo, Choice};
use serde_json::{Value, json};
use tokio::time::{Instant, timeout, timeout_at};

use ainkrad_redact::Redactor;

use crate::acp::Agent;
use crate::state::{AgentConfig, Config};
use crate::tools;

/// How long an agent gets to start and open a session. `npx` may download it the first time.
const START: Duration = Duration::from_secs(60);
/// How long to listen for "logged out" after the session opens.
const SETTLE: Duration = Duration::from_secs(3);

/// Probes every configured agent at once, in the state folder `dir`. `logs/probe-<id>.log` gets
/// each agent's stderr.
pub async fn probe_all(config: &Config, dir: &Path) -> Vec<AgentInfo> {
    let probes = config
        .agents
        .iter()
        .map(|(id, agent)| probe(id, agent, dir));
    futures_util::future::join_all(probes).await
}

/// Probes one agent, as after installing it.
pub async fn probe(id: &str, agent: &AgentConfig, dir: &Path) -> AgentInfo {
    let log = dir.join("logs").join(format!("probe-{id}.log"));
    let cwd = dir.join("probe").join(id);
    let mut installable = false;
    // Its last stderr line goes to Core: mask it like every row.
    let (offers, error) = match check(agent, &cwd, &log).await {
        Ok(offers) => (offers, None),
        Err(failed) => {
            installable = failed.missing && tools::packages(id).is_some();
            let why = if installable {
                "Not installed on this machine.".to_owned()
            } else {
                failed.why
            };
            (
                Offers::default(),
                Some(Redactor::new().text(&why).into_owned()),
            )
        }
    };
    AgentInfo {
        id: id.to_owned(),
        name: agent.name.clone(),
        ready: error.is_none(),
        error,
        installable,
        installing: false,
        modes: offers.modes,
        models: offers.models,
    }
}

/// Why an agent isn't ready, and whether its program wasn't found at all.
struct Failed {
    why: String,
    missing: bool,
}

/// What an agent offers a new session: its modes and models, each with the one it starts in first.
#[derive(Debug, Default, PartialEq)]
pub struct Offers {
    /// The modes, the one a session starts in first.
    pub modes: Vec<Choice>,
    /// The models, the one a session starts with first.
    pub models: Vec<Choice>,
    /// The id of the `model` config option a pick is set through; `None` when the agent lists
    /// its models under `models` instead (picked with `session/set_model`).
    pub model_option: Option<String>,
}

impl Offers {
    /// Reads them from the agent's answer to `session/new`.
    pub fn from_session(answer: &Value) -> Self {
        let modes = &answer["modes"];
        let model = answer["configOptions"]
            .as_array()
            .and_then(|options| options.iter().find(|o| o["category"] == "model"));
        Self {
            modes: first(
                choices(&modes["availableModes"], "id"),
                modes["currentModeId"].as_str(),
            ),
            models: match model {
                Some(option) => first(
                    choices(&option["options"], "value"),
                    option["currentValue"].as_str(),
                ),
                None => first(
                    choices(&answer["models"]["availableModels"], "modelId"),
                    answer["models"]["currentModelId"].as_str(),
                ),
            },
            model_option: model.and_then(|o| o["id"].as_str()).map(str::to_owned),
        }
    }
}

fn choices(list: &Value, key: &str) -> Vec<Choice> {
    list.as_array()
        .into_iter()
        .flatten()
        .filter_map(|item| {
            let id = item[key].as_str()?;
            let name = item["name"].as_str().unwrap_or(id);
            Some(Choice {
                id: id.to_owned(),
                name: name.to_owned(),
            })
        })
        .collect()
}

/// Puts the current choice first.
fn first(mut list: Vec<Choice>, current: Option<&str>) -> Vec<Choice> {
    if let Some(at) = current.and_then(|c| list.iter().position(|x| x.id == c)) {
        let chosen = list.remove(at);
        list.insert(0, chosen);
    }
    list
}

async fn check(config: &AgentConfig, cwd: &Path, log: &Path) -> Result<Offers, Failed> {
    std::fs::create_dir_all(cwd).map_err(|e| Failed {
        why: format!("Couldn't make a folder to try it in: {e}"),
        missing: false,
    })?;
    let mut agent = match Agent::spawn(&config.command, cwd, &BTreeMap::new(), log) {
        Ok(agent) => agent,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            let program = config.command.first().map_or("", String::as_str);
            return Err(Failed {
                why: format!(
                    "`{program}` isn't installed, or isn't on the machine service's PATH."
                ),
                missing: true,
            });
        }
        Err(e) => {
            return Err(Failed {
                why: format!("It didn't start: {e}"),
                missing: false,
            });
        }
    };
    run(&mut agent, config, cwd).await.map_err(|why| Failed {
        why: match last_line(log) {
            Some(line) if !why.ends_with('.') => format!("{why}: {line}"),
            Some(line) => format!("{why} It said: {line}"),
            None => why,
        },
        missing: false,
    })
}

async fn run(agent: &mut Agent, config: &AgentConfig, cwd: &Path) -> Result<Offers, String> {
    let deadline = Instant::now() + START;
    let init = json!({ "protocolVersion": 1, "clientCapabilities": {} });
    call(agent, "initialize", init, deadline).await?;
    let session = call(
        agent,
        "session/new",
        json!({ "cwd": cwd, "mcpServers": [] }),
        deadline,
    )
    .await?;
    // Logged-out Claude still opens a session; it says so right after.
    while let Ok(Some(msg)) = timeout(SETTLE, agent.from.recv()).await {
        if logged_out(&msg) {
            return Err(NOT_LOGGED_IN.into());
        }
    }
    let mut offers = Offers::from_session(&session);
    // A session started without a pick opens in the machine's ask mode: list that one first, as the one it uses.
    offers.modes = first(offers.modes, config.ask_mode.as_deref());
    Ok(offers)
}

const NOT_LOGGED_IN: &str = "Not logged in.";

async fn call(
    agent: &mut Agent,
    method: &str,
    params: Value,
    deadline: Instant,
) -> Result<Value, String> {
    let id = agent
        .request(method, params)
        .await
        .map_err(|_| "It stopped while starting.".to_owned())?;
    loop {
        let msg = match timeout_at(deadline, agent.from.recv()).await {
            Err(_) => return Err(format!("It didn't answer within {} s.", START.as_secs())),
            Ok(None) => return Err("It stopped while starting.".into()),
            Ok(Some(msg)) => msg,
        };
        if logged_out(&msg) {
            return Err(NOT_LOGGED_IN.into());
        }
        if msg.get("method").is_some() {
            if let Some(request) = msg.get("id") {
                // It asks something of the client: a probe has nothing to give.
                let refuse = json!({ "jsonrpc": "2.0", "id": request, "error": { "code": -32601, "message": "not supported while checking" } });
                let _ = agent.write(&refuse).await;
            }
            continue;
        }
        if msg["id"] != id {
            continue;
        }
        return match msg.get("error") {
            None => Ok(msg["result"].clone()),
            // ACP's "authentication required".
            Some(error) if error["code"] == -32000 => Err(NOT_LOGGED_IN.into()),
            Some(error) => Err(format!(
                "It refused {method}: {}",
                error["message"].as_str().unwrap_or("no reason given")
            )),
        };
    }
}

fn logged_out(msg: &Value) -> bool {
    msg["method"] == "auth/status_update" && msg["params"]["state"] == "unauthenticated"
}

/// The agent's last words on stderr, short enough for one line in the app.
fn last_line(log: &Path) -> Option<String> {
    let text = std::fs::read_to_string(log).ok()?;
    let line = text
        .lines()
        .rev()
        .map(str::trim)
        .find(|line| !line.is_empty())?;
    Some(line.chars().take(200).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn offers_come_from_the_session_answer_current_first() {
        // Claude Code's answer: modes, and the model as a config option.
        let claude = json!({
            "modes": { "currentModeId": "default", "availableModes": [
                { "id": "acceptEdits", "name": "Accept edits" }, { "id": "default", "name": "Manual" } ] },
            "configOptions": [ { "id": "model", "category": "model", "currentValue": "opus",
                "options": [ { "value": "sonnet", "name": "Sonnet" }, { "value": "opus", "name": "Opus" } ] } ]
        });
        let offers = Offers::from_session(&claude);
        assert_eq!(
            offers
                .modes
                .iter()
                .map(|m| m.id.as_str())
                .collect::<Vec<_>>(),
            ["default", "acceptEdits"]
        );
        assert_eq!(offers.modes[0].name, "Manual");
        assert_eq!(
            offers
                .models
                .iter()
                .map(|m| m.id.as_str())
                .collect::<Vec<_>>(),
            ["opus", "sonnet"]
        );
        // The older `models` shape, and an agent with neither.
        let older = json!({ "models": { "currentModelId": "b", "availableModels": [
            { "modelId": "a", "name": "A" }, { "modelId": "b", "name": "B" } ] } });
        assert_eq!(offers.model_option.as_deref(), Some("model"));
        assert_eq!(Offers::from_session(&older).models[0].id, "b");
        assert_eq!(Offers::from_session(&older).model_option, None);
        assert_eq!(Offers::from_session(&json!({})), Offers::default());
        // The machine's ask mode leads, as a session without a pick opens in it.
        let listed = first(offers.modes.clone(), Some("acceptEdits"));
        assert_eq!(listed[0].id, "acceptEdits");
        assert_eq!(first(offers.modes.clone(), Some("none"))[0].id, "default");
    }
}
