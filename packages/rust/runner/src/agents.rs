//! Which configured agents work on this machine. Each probe starts the agent, sends `initialize`,
//! opens a session in `<state>/probe/<agent>`, and stops it. The folder is kept, so an agent that
//! files sessions by folder (Claude Code) files them all under one entry. An agent is ready when that
//! session opens and the agent doesn't say it is logged out within 3 s. The hello carries the
//! result, so the app only offers agents that work and can say why the others don't.

use std::path::Path;
use std::time::Duration;

use ainkrad_protocol::api::{AgentInfo, Choice};
use serde_json::{Value, json};
use tokio::time::{Instant, timeout_at};

use ainkrad_redact::Redactor;

use crate::acp::Agent;
use crate::state::{AgentConfig, Config};
use crate::tools;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, PoisonError};

/// How long an agent gets to start and open a session. `npx` may download it the first time. A small server takes
/// most of a minute for one: Claude's adapter needed 54 s on 2 cores and 1 GB, and every agent is checked at once,
/// so 60 s marked both Claude and Codex broken there (2026-12-25 walk).
const START: Duration = Duration::from_secs(180);
/// Probes every configured agent, one after another, in the state folder `dir`. `logs/probe-<id>.log` gets each
/// agent's stderr. One at a time: each starts a whole session, and two at once on a 1 GB server swapped so hard that
/// neither finished in 3 minutes, though one alone took under one (2026-12-25 walk).
pub async fn probe_all(config: &Config, dir: &Path) -> Vec<AgentInfo> {
    let mut found = Vec::with_capacity(config.agents.len());
    for (id, agent) in &config.agents {
        found.push(probe(id, agent, dir).await);
    }
    found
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
            // Missing, or put there by an install of ours that still fails its check: installing
            // again can fix it. Else that row had no button left, a dead end (2026-12-25 walk).
            let ours =
                tools::dir(dir).join("node").exists() || tools::dir(dir).join("bin").exists();
            installable = (failed.missing || ours) && tools::packages(id).is_some();
            let why = if failed.missing && installable {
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
        needs_login: agent.needs_login(),
        asks: crate::asks::asks(&agent.command, !offers.modes.is_empty(), &agent.env),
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
    // What a session sets too: the agent's own variables, and its home in the folder it's tried in.
    let mut env = config.env.clone();
    if let Some(home) = config
        .login
        .as_ref()
        .and_then(|login| login.home_env.clone())
    {
        env.insert(home, cwd.display().to_string());
    }
    let mut agent = match Agent::spawn(&config.command, cwd, &env, log) {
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
    let opened = match call(agent, "initialize", init, deadline).await {
        Ok(_) => {
            let new = json!({ "cwd": cwd, "mcpServers": [] });
            call(agent, "session/new", new, deadline).await
        }
        failed => failed,
    };
    let session = match opened {
        Ok(session) => session,
        // Logins are Core's, and each session brings one: that this machine has none of its own
        // only means the check can't list the modes and models.
        Err(why) if why == NOT_LOGGED_IN => return Ok(Offers::default()),
        Err(why) => return Err(why),
    };
    let mut offers = Offers::from_session(&session);
    // A session started without a pick opens in the machine's ask mode: list that one first, as the one it uses.
    offers.modes = first(offers.modes, config.ask_mode.as_deref());
    Ok(offers)
}

const NOT_LOGGED_IN: &str = "Not logged in.";
/// How a check that ran out of time begins: on a busy machine that says nothing new about the agent.
const TIMED_OUT: &str = "It didn't answer within";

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
            Err(_) => return Err(format!("{TIMED_OUT} {} s.", START.as_secs())),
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

/// The agent's last words on stderr, short enough for one line in the app; npm's reason when `npx` failed to start it.
fn last_line(log: &Path) -> Option<String> {
    let text = std::fs::read_to_string(log).ok()?;
    let line = crate::tools::npm_reason(&text).or_else(|| {
        text.lines()
            .rev()
            .map(str::trim)
            .find(|line| !line.is_empty())
    })?;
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

    #[test]
    fn a_first_check_that_ran_out_of_time_stays_checking() {
        let info = |error: Option<String>| AgentInfo {
            id: "claude".into(),
            name: "Claude Code".into(),
            ready: error.is_none(),
            error,
            installable: false,
            installing: false,
            needs_login: false,
            modes: Vec::new(),
            models: Vec::new(),
            asks: None,
        };
        let checking = info(Some(ainkrad_protocol::api::AGENT_CHECKING.into()));
        let list = AgentList::new(vec![checking.clone()]);
        list.found(info(Some(format!("{TIMED_OUT} 180 s."))));
        assert_eq!(list.list(), [checking]);
        list.found(info(None));
        assert!(list.list()[0].ready);
    }
}

/// The agents a machine's hello lists, kept current by the periodic check and by installs.
#[derive(Default)]
pub(crate) struct AgentList {
    list: Mutex<Vec<AgentInfo>>,
    /// Bumped as each install ends, so a check that started before it can't undo it.
    installs: AtomicU64,
}

/// Each configured agent as the first hello says it, before any check: not ready, "Checking…".
pub(crate) fn checking(config: &Config) -> Vec<AgentInfo> {
    config
        .agents
        .iter()
        .map(|(id, agent)| AgentInfo {
            id: id.clone(),
            name: agent.name.clone(),
            ready: false,
            error: Some(ainkrad_protocol::api::AGENT_CHECKING.to_owned()),
            installable: false,
            installing: false,
            needs_login: agent.needs_login(),
            modes: Vec::new(),
            models: Vec::new(),
            asks: None,
        })
        .collect()
}

impl AgentList {
    /// The list before any check ends ([`checking`]).
    pub(crate) fn new(list: Vec<AgentInfo>) -> Self {
        Self {
            list: Mutex::new(list),
            installs: AtomicU64::default(),
        }
    }

    /// The list as a hello says it.
    pub(crate) fn list(&self) -> Vec<AgentInfo> {
        self.lock().clone()
    }

    /// Where installs stand: what a periodic check passes to [`AgentList::checked`].
    pub(crate) fn installs(&self) -> u64 {
        self.installs.load(Ordering::SeqCst)
    }

    /// A periodic check's result, from when installs stood at `since`. An install that ended
    /// meanwhile makes it stale, so it is dropped; one still going stays `installing`.
    pub(crate) fn checked(&self, mut found: Vec<AgentInfo>, since: u64) {
        let mut list = self.lock();
        if self.installs() != since {
            return;
        }
        for agent in &mut found {
            // A re-check that only ran out of time keeps a working agent working: a 1 GB server's 10-minute re-check
            // marked Claude broken there and refused every session until the next one (2026-12-25 walk).
            let timed_out = agent
                .error
                .as_deref()
                .is_some_and(|e| e.starts_with(TIMED_OUT));
            if let Some(old) = list
                .iter()
                .find(|old| old.id == agent.id && (old.installing || (old.ready && timed_out)))
            {
                *agent = old.clone();
            }
        }
        *list = found;
    }

    /// One agent's first check: it replaces its "Checking…". One that only ran out of time stays
    /// "Checking…", so Core keeps what it knew: the machine is linked now, and a session starting the
    /// same agent on a 1 GB server can slow the check past its limit (2026-12-25 walk). The next
    /// check settles it.
    pub(crate) fn found(&self, found: AgentInfo) {
        if found
            .error
            .as_deref()
            .is_some_and(|e| e.starts_with(TIMED_OUT))
        {
            return;
        }
        if let Some(known) = self.lock().iter_mut().find(|known| known.id == found.id) {
            *known = found;
        }
    }

    /// Marks a missing agent `installing`; false when it isn't missing or is installing already.
    pub(crate) fn start_installing(&self, id: &str) -> bool {
        match self.lock().iter_mut().find(|known| known.id == id) {
            Some(known) if known.installable && !known.installing => {
                known.installing = true;
                true
            }
            _ => false,
        }
    }

    /// An install ended, and `found` is how the agent checks now.
    pub(crate) fn installed(&self, found: AgentInfo) {
        let mut list = self.lock();
        if let Some(known) = list.iter_mut().find(|known| known.id == found.id) {
            *known = found;
        }
        self.installs.fetch_add(1, Ordering::SeqCst);
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Vec<AgentInfo>> {
        self.list.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

#[cfg(test)]
mod list_tests {
    use super::*;

    fn agent(installable: bool, ready: bool) -> AgentInfo {
        AgentInfo {
            id: "gemini".into(),
            name: "Antigravity".into(),
            ready,
            error: None,
            installable,
            installing: false,
            needs_login: false,
            modes: vec![],
            models: vec![],
            asks: None,
        }
    }

    #[test]
    fn a_check_from_before_an_install_ended_does_not_undo_it() {
        let agents = AgentList::new(vec![agent(true, false)]);
        let since = agents.installs();
        assert!(agents.start_installing("gemini"));
        assert!(!agents.start_installing("gemini"), "one install at a time");
        // A check finishing mid-install keeps it installing.
        agents.checked(vec![agent(true, false)], since);
        assert!(agents.list()[0].installing);
        agents.installed(agent(false, true));
        // A check that started before the install ended is stale.
        agents.checked(vec![agent(true, false)], since);
        assert!(agents.list()[0].ready);
        assert!(!agents.start_installing("gemini"), "not missing any more");
    }

    #[test]
    fn a_re_check_that_times_out_keeps_a_ready_agent_ready_but_a_real_failure_does_not() {
        let agents = AgentList::new(vec![agent(false, true)]);
        let failed = |why: &str| AgentInfo {
            error: Some(why.into()),
            ..agent(false, false)
        };
        agents.checked(
            vec![failed("It didn't answer within 180 s.")],
            agents.installs(),
        );
        assert!(agents.list()[0].ready);
        agents.checked(
            vec![failed("It stopped while starting.")],
            agents.installs(),
        );
        assert!(!agents.list()[0].ready);
    }
}
