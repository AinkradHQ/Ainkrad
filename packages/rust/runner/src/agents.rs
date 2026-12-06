//! Which configured agents work on this machine. Each probe starts the agent, sends `initialize`,
//! opens a session in `<state>/probe/<agent>`, and stops it. The folder is kept, so an agent that
//! files sessions by folder (Claude Code) files them all under one entry. An agent is ready when that
//! session opens and the agent doesn't say it is logged out within 3 s. The hello carries the
//! result, so the app only offers agents that work and can say why the others don't.

use std::collections::BTreeMap;
use std::path::Path;
use std::time::Duration;

use ainkrad_protocol::api::AgentInfo;
use serde_json::{Value, json};
use tokio::time::{Instant, timeout, timeout_at};

use ainkrad_redact::Redactor;

use crate::acp::Agent;
use crate::state::{AgentConfig, Config};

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

async fn probe(id: &str, agent: &AgentConfig, dir: &Path) -> AgentInfo {
    let log = dir.join("logs").join(format!("probe-{id}.log"));
    let cwd = dir.join("probe").join(id);
    // Its last stderr line goes to Core: mask it like every row.
    let error = check(agent, &cwd, &log)
        .await
        .err()
        .map(|why| Redactor::new().text(&why).into_owned());
    AgentInfo {
        id: id.to_owned(),
        name: agent.name.clone(),
        ready: error.is_none(),
        error,
    }
}

async fn check(config: &AgentConfig, cwd: &Path, log: &Path) -> Result<(), String> {
    std::fs::create_dir_all(cwd)
        .map_err(|e| format!("Couldn't make a folder to try it in: {e}"))?;
    let result = run(config, cwd, log).await;
    result.map_err(|why| match last_line(log) {
        Some(line) if !why.ends_with('.') => format!("{why}: {line}"),
        Some(line) => format!("{why} It said: {line}"),
        None => why,
    })
}

async fn run(config: &AgentConfig, cwd: &Path, log: &Path) -> Result<(), String> {
    let mut agent =
        Agent::spawn(&config.command, cwd, &BTreeMap::new(), log).map_err(|e| {
            match (e.kind(), config.command.first()) {
                (std::io::ErrorKind::NotFound, Some(program)) => {
                    format!("`{program}` isn't installed, or isn't on the machine service's PATH.")
                }
                _ => format!("It didn't start: {e}"),
            }
        })?;
    let deadline = Instant::now() + START;
    let init = json!({ "protocolVersion": 1, "clientCapabilities": {} });
    call(&mut agent, "initialize", init, deadline).await?;
    call(
        &mut agent,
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
    Ok(())
}

const NOT_LOGGED_IN: &str = "Not logged in.";

async fn call(
    agent: &mut Agent,
    method: &str,
    params: Value,
    deadline: Instant,
) -> Result<(), String> {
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
            None => Ok(()),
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
