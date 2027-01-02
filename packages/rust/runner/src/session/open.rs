//! Opening a session: its worktree, logins and agent, then ACP's `initialize`, a new or
//! reloaded session, and the mode and model asked for.

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::sync::Arc;

use ainkrad_protocol::api::{SessionState, Update};
use ainkrad_protocol::link::{Resume, SessionStart, instructions};
use serde_json::{Value, json};
use tokio::sync::mpsc;

use super::turn::{Takes, mode_ids};
use super::{Command, Session, Shared, Stop};
use crate::acp::Agent;
use crate::outbox::Meta;
use crate::state::{AgentConfig, State};

impl Session {
    /// Prepares everything the session needs and opens its agent's session.
    pub(super) async fn open(
        shared: Arc<Shared>,
        start: &SessionStart,
        commands: mpsc::UnboundedReceiver<Command>,
        told: bool,
    ) -> Result<Self, Stop> {
        let Some(config) = shared.config.agents.get(&start.agent).cloned() else {
            return Err(Stop::Failed(format!(
                "This machine has no agent `{}`: add it under [agents] in config.toml.",
                start.agent
            )));
        };
        // Logins are Core's: without an account the agent doesn't fall back to the machine's own.
        if start.login.is_none() && start.resume.is_none() && config.needs_login() {
            return Err(Stop::Failed(format!(
                "Core has no {} account to use. Add one in Settings → Logins.",
                config.name
            )));
        }
        // Written by `serve`, and renewed since if it was near its end.
        let github = crate::github::folder(&shared.dir, start.session_id.as_str());
        let work = {
            let (shared, start) = (Arc::clone(&shared), start.clone());
            tokio::task::spawn_blocking(move || shared.workspace.prepare_start(&start))
                .await
                .map_err(|e| Stop::Failed(e.to_string()))?
                .map_err(|e| Stop::Failed(e.to_string()))?
        };
        let folder = crate::logins::folder(&shared.dir, start.session_id.as_str());
        let login_folder = format!("{}/", folder.display());
        // Blocking: it writes files, and OpenCode's sign-in is loaded by running OpenCode.
        let applied = {
            let (config, login, machine) =
                (config.clone(), start.login.clone(), shared.redactor.clone());
            let resumed = start.resume.is_some();
            tokio::task::spawn_blocking(move || {
                crate::logins::apply(&folder, &config, login.as_ref(), resumed, &machine)
            })
            .await
            .map_err(|e| Stop::Failed(e.to_string()))?
        }
        .map_err(|e| Stop::Failed(format!("Couldn't write the {} login: {e}", config.name)))?;
        let mut redactor = applied.redactor;
        let mut env = config.env.clone();
        // Claude's todo tool is off over the SDK until asked for, so it couldn't share a plan and
        // wrote one as text (2026-12-26 live pass); with these it loads TodoWrite and the app shows
        // the plan card. A machine's config.toml can still set them otherwise.
        // Its own memory is off: the Brain does the remembering, and two memories would disagree.
        // (Codex's is off unless its own config turns it on; the others have none.)
        if start.agent == "claude" {
            for key in [
                "CLAUDE_CODE_ENABLE_TODO_TOOLS",
                "CLAUDE_CODE_ENABLE_TASKS",
                "CLAUDE_CODE_DISABLE_AUTO_MEMORY",
            ] {
                env.entry(key.to_owned()).or_insert_with(|| "1".to_owned());
            }
        }
        // An agent without modes asks through its own setting (OpenCode's is off until told).
        let command = config.command.clone();
        let mut env = tokio::task::spawn_blocking(move || {
            crate::asks::turn_on(&command, &mut env);
            env
        })
        .await
        .map_err(|e| Stop::Failed(e.to_string()))?;
        env.extend(start.env.clone());
        env.extend(applied.env);
        let exe = std::env::current_exe().unwrap_or_default();
        for token in crate::github::tokens(&github) {
            redactor.known("github_token", &token);
        }
        env.extend(crate::github::env(Some(&github), &exe));
        // A folder laid out like a repo is none to the agent's git: its settings could name a
        // program to run.
        crate::github::set(&mut env, "safe.bareRepository", "explicit");
        let log = shared.logs.join(format!("{}.log", start.session_id));
        let agent = Agent::spawn(&config.command, &work, &env, &log)
            .map_err(|e| Stop::Failed(format!("Couldn't start {}: {e}", config.name)))?;
        let meta = Meta {
            agent: start.agent.clone(),
            repo_url: start.repo_url.clone(),
            repos: start.repos.clone(),
            focus: start.focus.clone(),
            branch: start.branch.clone(),
            base: start.base.clone(),
            mode: start.mode.clone(),
            acp_id: String::new(),
            state: SessionState::Working,
            notes: start.notes,
            brief: start.brief.clone(),
            told,
        };
        let mut session = Self {
            id: start.session_id.clone(),
            shared,
            commands,
            agent,
            meta,
            loading: false,
            queued: VecDeque::new(),
            takes: Takes::default(),
            asks: HashMap::new(),
            config_requests: HashMap::new(),
            redactor,
            hidden: HashSet::new(),
            login_folder,
            root: format!("{}/", work.display()),
            written: applied.written,
            switch: None,
            said: None,
            notes: None,
            brief: None,
            background: HashSet::new(),
            words: String::new(),
        };
        let init =
            json!({ "protocolVersion": 1, "clientCapabilities": super::rest::capabilities() });
        let init = session.call("initialize", init).await?;
        let resumable = init["agentCapabilities"]["loadSession"] == true;
        if let Some(method) = sign_in(&config, &env, &init) {
            session
                .call("authenticate", json!({ "methodId": method }))
                .await?;
        }
        let takes = &init["agentCapabilities"]["promptCapabilities"];
        session.takes = Takes {
            images: takes["image"] == true,
            files: takes["embeddedContext"] == true,
        };
        // Claude Code signs every commit "Co-Authored-By: Claude" and every PR "Generated with
        // Claude Code": the work is the person's, so both go (Claude's adapter passes these SDK
        // settings through; other agents ignore `_meta.claudeCode`).
        let meta = json!({ "claudeCode": { "options": { "settings": {
            "attribution": { "commit": "", "pr": "" }, "includeCoAuthoredBy": false } } } });
        let mut cwd = json!({ "cwd": work, "mcpServers": [], "_meta": meta });
        // The notes tools, when the owner allows AI access: this binary's `mcp`. The machine's
        // token goes in a 0600 file the session removes, never in the agent's environment, which
        // an agent may print to its log.
        if start.notes {
            let dir = State::at(&session.shared.dir);
            match crate::mcp::server(&dir, start.session_id.as_str(), &exe) {
                Ok(Some((server, file))) => {
                    cwd["mcpServers"] = json!([server]);
                    session.notes = Some(file);
                }
                Ok(None) => tracing::warn!(
                    session = %start.session_id,
                    "no notes tools for this session: the machine's credentials couldn't be read"
                ),
                Err(error) => tracing::warn!(
                    session = %start.session_id, %error,
                    "no notes tools for this session: their token file couldn't be written"
                ),
            }
        }
        // ACP's `systemPrompt` (unstable): agents that offer it learn to branch like a developer.
        let system_prompt = &init["agentCapabilities"]["sessionCapabilities"]["systemPrompt"];
        let takes_prompt = system_prompt.is_object() || *system_prompt == true;
        if takes_prompt {
            let text = instructions(start);
            cwd["systemPrompt"] =
                json!({ "mode": "append", "content": [{ "type": "text", "text": text }] });
        }
        // The modes the agent offers; each agent names its own, so another agent's mode is skipped, not sent.
        let offered: Vec<String>;
        let answer: Value;
        match &start.resume {
            Some(Resume { acp_session_id }) if resumable => {
                let mut params = cwd;
                params["sessionId"] = json!(acp_session_id);
                // Reloaded before the agent took its first prompt (refused, then moved to another
                // account): it still has to be told.
                if !told {
                    session.brief.clone_from(&start.brief);
                }
                session.loading = true;
                let loaded = session.call("session/load", params).await?;
                session.loading = false;
                offered = mode_ids(&loaded);
                answer = loaded;
                session.meta.acp_id.clone_from(acp_session_id);
            }
            resume => {
                let new = session.call("session/new", cwd).await?;
                // A new agent session knows nothing yet, whatever the one before it was told.
                session.meta.told = false;
                session.brief.clone_from(&start.brief);
                offered = mode_ids(&new);
                session.meta.acp_id = new["sessionId"].as_str().unwrap_or_default().to_owned();
                answer = new;
                if resume.is_some() {
                    let note = "This agent can't reload a session, so it starts a new one: it doesn't remember the earlier turns.";
                    session.emit(Update::Acp(json!({ "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": note } })));
                }
            }
        }
        // A mode is a preference: one the agent doesn't offer or refuses leaves its own, and the session goes on.
        let offers = |mode: &String| offered.is_empty() || offered.contains(mode);
        if let Some(mode) = start
            .mode
            .clone()
            .filter(offers)
            .or(config.ask_mode.filter(offers))
        {
            let params = json!({ "sessionId": session.meta.acp_id, "modeId": mode });
            match session.call("session/set_mode", params).await {
                Err(Stop::Failed(why)) => {
                    tracing::warn!(session = %session.id, %why, "mode not set")
                }
                Err(stop) => return Err(stop),
                Ok(_) => {}
            }
        }
        // The model, like the mode, is a preference: one the agent doesn't offer is skipped. Agents
        // that list models without a `model` config option take ACP `session/set_model`.
        let offers = crate::agents::Offers::from_session(&answer);
        let asked = start.model.as_ref();
        let offered = asked.and_then(|model| offers.models.iter().find(|m| &m.id == model));
        if let Some(model) = offered {
            let acp_id = &session.meta.acp_id;
            let (method, params) = match offers.model_option {
                Some(config_id) => (
                    "session/set_config_option",
                    json!({ "sessionId": acp_id, "configId": config_id, "value": model.id }),
                ),
                None => (
                    "session/set_model",
                    json!({ "sessionId": acp_id, "modelId": model.id }),
                ),
            };
            match session.call(method, params).await {
                Err(Stop::Failed(why)) => {
                    tracing::warn!(session = %session.id, %why, "model not set");
                    let text = format!(
                        "Couldn't set the model to {}: this session runs on the agent's own.",
                        model.name
                    );
                    session.emit(Update::Note { text });
                }
                Err(stop) => return Err(stop),
                // The agent answers with every setting as it is now. Left unsaid, the session kept
                // what the agent reported when its mode was set, before the model: a session
                // started on Sonnet read "Default" from its first row (2027-01-01 walk).
                Ok(set) if set["configOptions"].is_array() => {
                    let update = json!({ "sessionUpdate": "config_option_update", "configOptions": set["configOptions"] });
                    session.emit(Update::Acp(update));
                }
                Ok(_) => {}
            }
        } else if let Some(model) = asked {
            // Chosen by the person or by Core: a start on another model than asked says so.
            let text =
                format!("This agent doesn't offer the model {model} here: it runs on its own.");
            session.emit(Update::Note { text });
        }
        session.set_state(SessionState::Working);
        Ok(session)
    }
}

/// The sign-in method to choose after `initialize`: the configured one, when the agent offers it
/// and the session holds the login's key. A sign-in kept in a file (agy's Google one) is read at
/// start, with no method chosen.
fn sign_in<'a>(
    config: &'a AgentConfig,
    env: &BTreeMap<String, String>,
    init: &Value,
) -> Option<&'a str> {
    let key = config.login.as_ref().and_then(|l| l.token_env.as_ref());
    if key.is_some_and(|name| !env.contains_key(name)) {
        return None;
    }
    let offered = init["authMethods"].as_array()?;
    let method = config.authenticate.as_deref();
    method.filter(|method| offered.iter().any(|m| m["id"] == *method))
}

#[cfg(test)]
mod sign_in_tests {
    use super::*;

    fn agent(method: Option<&str>, key: Option<&str>) -> AgentConfig {
        AgentConfig {
            name: "Antigravity".into(),
            command: vec!["agy".into()],
            ask_mode: None,
            authenticate: method.map(Into::into),
            env: Default::default(),
            login: Some(crate::state::LoginConfig {
                token_env: key.map(Into::into),
                ..Default::default()
            }),
        }
    }

    #[test]
    fn signs_in_with_an_offered_method_only_when_the_session_has_the_key() {
        let init =
            json!({ "authMethods": [{ "id": "oauth-personal" }, { "id": "gemini-api-key" }] });
        let keyed = BTreeMap::from([("GEMINI_API_KEY".to_owned(), "made-up".to_owned())]);
        let none = BTreeMap::new();
        let gemini = agent(Some("gemini-api-key"), Some("GEMINI_API_KEY"));
        assert_eq!(sign_in(&gemini, &keyed, &init), Some("gemini-api-key"));
        // Signed in with Google: the file is read at start, and no method is chosen.
        assert_eq!(sign_in(&gemini, &none, &init), None);
        assert_eq!(
            sign_in(&agent(Some("other"), Some("GEMINI_API_KEY")), &keyed, &init),
            None
        );
        assert_eq!(sign_in(&agent(None, None), &none, &init), None);
        assert_eq!(sign_in(&gemini, &keyed, &json!({})), None);
    }
}
