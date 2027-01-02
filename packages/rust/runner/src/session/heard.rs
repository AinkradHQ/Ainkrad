//! What a running session hears at any point of a turn (Core's commands and what its agent
//! sends), and how it asks its agent and answers it.

use ainkrad_protocol::api::{Ask, AskOption, SessionState, Update};
use ainkrad_protocol::ids::LoginId;
use regex::Regex;
use serde_json::{Value, json};
use std::collections::HashSet;
use std::sync::LazyLock;

use super::{Command, Heard, Session, Stop, readonly, relative};

/// A provider's error as the Antigravity CLI words it: "agent executor error: generating and
/// executing: Error 429, Message: You exceeded your current quota…, Status: RESOURCE_EXHAUSTED…".
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; the test below compiles it"
)]
static PROVIDER_ERROR: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"\A\s*(?:[^\n:]{1,40}: ){0,3}Error [45]\d\d, Message: ").expect("a valid pattern")
});

/// How much of a turn's words is kept to tell an error from an answer.
const SAID: usize = 4096;

impl Session {
    /// The Core account the agent runs on, when it has one.
    fn login_id(&self) -> Option<LoginId> {
        (self.written.as_ref())
            .and_then(crate::logins::Written::id)
            .map(|id| LoginId::from(id.to_owned()))
    }

    /// A prompt the agent answered with nothing but its provider's error, ending the turn as if it
    /// had worked: a refusal like any other. The Antigravity CLI does this on a 429, so its account
    /// stayed "Ready" and the session was filed as done (2027-01-01 walk).
    pub(super) fn refused_in_words(&mut self, result: Value) -> Result<Value, Stop> {
        match (self.said.take()).filter(|said| PROVIDER_ERROR.is_match(said)) {
            Some(error) => Err(Stop::Refused {
                error,
                login: self.login_id(),
            }),
            None => Ok(result),
        }
    }

    /// Sends a request and waits for its answer, taking everything else on the way.
    pub(super) async fn call(&mut self, method: &str, params: Value) -> Result<Value, Stop> {
        let id = self
            .agent
            .request(method, params)
            .await
            .map_err(|e| Stop::Failed(format!("The agent stopped: {e}")))?;
        loop {
            match self.hear().await {
                Heard::Core(None) => return Err(Stop::Ended),
                Heard::Core(Some(Command::Prompt(turn))) => self.queued.push_back(turn),
                Heard::Core(Some(command)) => self.command(command).await,
                Heard::Agent(None) => return Err(Stop::Failed("The agent stopped.".into())),
                Heard::Agent(Some(msg)) if msg.get("method").is_none() && msg["id"] == id => {
                    let Some(error) = msg.get("error") else {
                        return Ok(msg["result"].clone());
                    };
                    let said = error["message"].as_str().unwrap_or("no reason given");
                    // What it says about a limit is often only in the data.
                    let said = match error.get("data") {
                        Some(data) if !data.is_null() => format!("{said} {data}"),
                        _ => said.to_owned(),
                    };
                    let login = self.login_id();
                    return Err(match method {
                        "session/prompt" => Stop::Refused { error: said, login },
                        "session/new" | "session/load" => Stop::Refused {
                            error: format!("The agent refused {method}: {said}"),
                            login,
                        },
                        _ => Stop::Failed(format!("The agent refused {method}: {said}")),
                    });
                }
                Heard::Agent(Some(msg)) => self.take_from_agent(msg).await,
            }
        }
    }

    pub(super) async fn reply(&mut self, id: Value, result: Value) {
        let _ = self
            .agent
            .write(&json!({ "jsonrpc": "2.0", "id": id, "result": result }))
            .await;
    }

    pub(super) async fn hear(&mut self) -> Heard {
        tokio::select! {
            msg = self.agent.from.recv() => Heard::Agent(msg),
            command = self.commands.recv() => Heard::Core(command),
        }
    }

    /// Answers, cancels and mode changes, at any point of a turn.
    pub(super) async fn command(&mut self, command: Command) {
        match command {
            Command::Prompt(turn) => self.queued.push_back(turn),
            Command::Answer {
                ask_id,
                option_id,
                rule,
            } => {
                let Some(id) = self.asks.remove(&ask_id) else {
                    tracing::warn!(session = %self.id, "skipped an answer to an ask that isn't open");
                    return;
                };
                let outcome = json!({ "outcome": "selected", "optionId": option_id });
                self.reply(id, json!({ "outcome": outcome })).await;
                self.emit(Update::Answer {
                    ask_id,
                    option_id,
                    rule,
                });
                self.set_state(SessionState::Working);
            }
            Command::Cancel => {
                let params = json!({ "sessionId": self.meta.acp_id });
                let cancel =
                    json!({ "jsonrpc": "2.0", "method": "session/cancel", "params": params });
                let _ = self.agent.write(&cancel).await;
                for (_, id) in std::mem::take(&mut self.asks) {
                    self.reply(id, json!({ "outcome": { "outcome": "cancelled" } }))
                        .await;
                }
                self.stop_background().await;
            }
            Command::GitHub(github) => {
                for token in github.owners.values().chain([&github.token]) {
                    self.redactor.known("github_token", token);
                }
            }
            // Its answer is skipped like any answer nobody waits for.
            Command::Mode(mode) => {
                let params = json!({ "sessionId": self.meta.acp_id, "modeId": mode });
                let _ = self.agent.request("session/set_mode", params).await;
            }
            Command::Login { login, note } => {
                self.emit(Update::Note { text: note });
                if login.is_some() {
                    self.switch = login;
                }
            }
            // The agent answers with every setting; `take_from_agent` turns that into a config update.
            Command::Config { id, value, note } => {
                let params =
                    json!({ "sessionId": self.meta.acp_id, "configId": id, "value": value });
                if let Ok(request) = self
                    .agent
                    .request("session/set_config_option", params)
                    .await
                {
                    self.config_requests.insert(request, note);
                }
            }
        }
    }

    /// A notification or request from the agent.
    pub(super) async fn take_from_agent(&mut self, msg: Value) {
        let id = msg.get("id").cloned();
        match (msg["method"].as_str(), id) {
            (Some("session/update"), _) if self.loading => {}
            (Some("session/update"), _) => {
                let mut update = msg["params"]["update"].clone();
                if own_step(&update, &self.login_folder, &mut self.hidden) {
                    return;
                }
                match update["sessionUpdate"].as_str() {
                    Some("agent_message_chunk") => {
                        let text = update["content"]["text"].as_str();
                        if let Some((said, text)) = self.said.as_mut().zip(text)
                            && said.len() < SAID
                        {
                            said.push_str(text);
                        }
                        self.heard_words(text.unwrap_or_default());
                    }
                    Some("tool_call") => {
                        self.said = None;
                        self.words.clear();
                    }
                    // The adapter's word on work that outlives a turn: the session's state, never a row.
                    Some(kind) if kind.starts_with("async_task_") => {
                        return self.heard_background(kind, &update);
                    }
                    _ => {}
                }
                name_own_tool(&mut update);
                self.redactor.json(&mut update);
                relative(&mut update, &self.root);
                self.emit(Update::Acp(update));
            }
            (Some("session/request_permission"), Some(id)) => {
                // A step that only looks (git status, ls, a file read) runs without asking, even in
                // Manual: answering each one was most of a new user's clicks (2026-12-25 walk).
                let allow = msg["params"]["options"].as_array().and_then(|options| {
                    options.iter().find(|option| option["kind"] == "allow_once")
                });
                if let Some(allow) =
                    allow.filter(|_| readonly::only_reads(&msg["params"]["toolCall"], &self.root))
                {
                    let outcome = json!({ "outcome": "selected", "optionId": allow["optionId"] });
                    self.reply(id, json!({ "outcome": outcome })).await;
                    return;
                }
                let ask_id = format!("ask-{}", self.shared.outbox.next_seq(&self.id));
                let mut tool_call = msg["params"]["toolCall"].clone();
                // Read from the step as the agent sent it, before its paths are shortened.
                let edits_inside = readonly::edits_inside(&tool_call, &self.root);
                let runs_inside = readonly::runs_inside(&tool_call, &self.root);
                let mut parts = json!(readonly::parts(&tool_call, &self.root));
                for shown in [&mut tool_call, &mut parts] {
                    self.redactor.json(shown);
                    relative(shown, &self.root);
                }
                let options = msg["params"]["options"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .map(|option| AskOption {
                        option_id: option["optionId"].as_str().unwrap_or_default().to_owned(),
                        name: option["name"].as_str().unwrap_or_default().to_owned(),
                        kind: option["kind"].as_str().unwrap_or_default().to_owned(),
                    })
                    .collect();
                self.asks.insert(ask_id.clone(), id);
                self.emit(Update::Ask(Ask {
                    ask_id,
                    tool_call,
                    options,
                    edits_inside,
                    runs_inside,
                    parts: serde_json::from_value(parts).unwrap_or_default(),
                    always: None,
                }));
                // What hello reports: Core keeps the open question only for `asking`.
                self.set_state(SessionState::Asking);
            }
            (Some(method), Some(id)) => {
                let error = json!({ "code": -32601, "message": format!("{method} isn't offered") });
                let _ = self
                    .agent
                    .write(&json!({ "jsonrpc": "2.0", "id": id, "error": error }))
                    .await;
            }
            // Other answers nobody waits for (like a late set_mode) are skipped.
            (None, Some(id)) => {
                let Some(note) = (id.as_u64()).and_then(|id| self.config_requests.remove(&id))
                else {
                    return;
                };
                let options = &msg["result"]["configOptions"];
                if options.is_array() {
                    let update = json!({ "sessionUpdate": "config_option_update", "configOptions": options });
                    self.emit(Update::Acp(update));
                    // Only an agent that took the setting is said to be on it.
                    if let Some(text) = note {
                        self.emit(Update::Note { text });
                    }
                }
            }
            // Other notifications.
            _ => {}
        }
    }
}

/// Whether `update` is a step on the agent's own files (agy reads its tool list from its home, which
/// sits in the session's login folder, `logins`): plumbing, never a row. A `tool_call` decides; its
/// later updates follow it until one ends it.
fn own_step(update: &Value, logins: &str, hidden: &mut HashSet<String>) -> bool {
    let Some(id) = update["toolCallId"].as_str() else {
        return false;
    };
    if update["sessionUpdate"] != "tool_call" {
        let own = hidden.contains(id);
        if own && matches!(update["status"].as_str(), Some("completed" | "failed")) {
            hidden.remove(id);
        }
        return own;
    }
    let paths: Vec<&str> = update["locations"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|l| l["path"].as_str())
        .collect();
    let own = !paths.is_empty() && paths.iter().all(|p| p.starts_with(logins));
    if own {
        hidden.insert(id.to_owned());
    }
    own
}

/// Names a call to one of the notes tools in plain words, found by the tool in its title:
/// "MCP Tool notes_search" (Antigravity) or "mcp__lore__notes_search" (Claude).
fn name_own_tool(update: &mut Value) {
    let Some(title) = update["title"].as_str() else {
        return;
    };
    let prefix = format!("mcp__{}__", crate::mcp::SERVER);
    let name = title
        .strip_prefix("MCP Tool ")
        .or_else(|| title.strip_prefix(prefix.as_str()));
    if let Some((title, kind)) = name.and_then(crate::mcp::step) {
        update["title"] = json!(title);
        update["kind"] = json!(kind);
    }
}

#[cfg(test)]
mod own_step_tests {
    use super::*;

    const LOGINS: &str = "/m/logins/ses_1/";

    #[test]
    fn steps_on_the_agents_own_files_are_hidden_until_they_end() {
        let mut hidden = HashSet::new();
        let own = json!({ "sessionUpdate": "tool_call", "toolCallId": "t1",
            "locations": [{ "path": "/m/logins/ses_1/.gemini/antigravity-cli/mcp/lore/notes_read.json" }] });
        assert!(own_step(&own, LOGINS, &mut hidden));
        let running = json!({ "sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "in_progress" });
        assert!(own_step(&running, LOGINS, &mut hidden));
        let done = json!({ "sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed" });
        assert!(own_step(&done, LOGINS, &mut hidden));
        assert!(hidden.is_empty());
        let repo = json!({ "sessionUpdate": "tool_call", "toolCallId": "t2", "locations": [{ "path": "/m/work/ses_1/README.md" }] });
        assert!(!own_step(&repo, LOGINS, &mut hidden));
        let command =
            json!({ "sessionUpdate": "tool_call", "toolCallId": "t3", "kind": "execute" });
        assert!(!own_step(&command, LOGINS, &mut hidden));
    }

    #[test]
    fn only_a_tool_call_decides() {
        let mut hidden = HashSet::new();
        // A path that only holds the folder further in isn't in it.
        let elsewhere = json!({ "sessionUpdate": "tool_call", "toolCallId": "t1",
            "locations": [{ "path": "/tmp/m/logins/ses_1/a.json" }] });
        assert!(!own_step(&elsewhere, LOGINS, &mut hidden));
        let update = json!({ "sessionUpdate": "tool_call_update", "toolCallId": "t2",
            "locations": [{ "path": "/m/logins/ses_1/a.json" }] });
        assert!(!own_step(&update, LOGINS, &mut hidden));
    }

    #[test]
    fn the_notes_tools_read_as_sentences() {
        let named = |title: &str| {
            let mut update =
                json!({ "sessionUpdate": "tool_call", "title": title, "kind": "other" });
            name_own_tool(&mut update);
            format!(
                "{} ({})",
                update["title"].as_str().unwrap(),
                update["kind"].as_str().unwrap()
            )
        };
        assert_eq!(
            named("MCP Tool notes_search"),
            "Searched your notes (search)"
        );
        assert_eq!(named("mcp__lore__notes_read"), "Read a note (read)");
        assert_eq!(named("mcp__lore__notes_write"), "Wrote a note (edit)");
        assert_eq!(
            named("mcp__other__notes_read"),
            "mcp__other__notes_read (other)"
        );
        assert_eq!(
            named("MCP Tool open_ticket"),
            "MCP Tool open_ticket (other)"
        );
    }
}

#[cfg(test)]
mod tests {
    use super::PROVIDER_ERROR;

    #[test]
    fn a_provider_error_is_told_from_an_answer() {
        for error in [
            "Error 429, Message: You exceeded your current quota, Status: RESOURCE_EXHAUSTED",
            "agent executor error: generating and executing: Error 429, Message: You exceeded…",
            "\nError 503, Message: The model is overloaded., Status: UNAVAILABLE",
        ] {
            assert!(PROVIDER_ERROR.is_match(error), "{error}");
        }
        for answer in [
            "The API answers Error 429, Message: … when the quota is used up.",
            "I fixed the retry: on `Error 429, Message: …` the client now waits.",
            "Done.\nError 429, Message: was the cause.",
        ] {
            assert!(!PROVIDER_ERROR.is_match(answer), "{answer}");
        }
    }
}
