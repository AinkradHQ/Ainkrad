//! What a running session hears at any point of a turn: Core's commands and what its agent
//! sends.

use ainkrad_protocol::api::{Ask, AskOption, SessionState, Update};
use serde_json::{Value, json};
use std::collections::HashSet;

use super::{Command, Session, relative};

impl Session {
    /// Answers, cancels and mode changes, at any point of a turn.
    pub(super) async fn command(&mut self, command: Command) {
        match command {
            Command::Prompt(turn) => self.queued.push_back(turn),
            Command::Answer { ask_id, option_id } => {
                let Some(id) = self.asks.remove(&ask_id) else {
                    tracing::warn!(session = %self.id, "skipped an answer to an ask that isn't open");
                    return;
                };
                let outcome = json!({ "outcome": "selected", "optionId": option_id });
                self.reply(id, json!({ "outcome": outcome })).await;
                self.emit(Update::Answer { ask_id, option_id });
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
            Command::Config { id, value } => {
                let params =
                    json!({ "sessionId": self.meta.acp_id, "configId": id, "value": value });
                if let Ok(request) = self
                    .agent
                    .request("session/set_config_option", params)
                    .await
                {
                    self.config_requests.insert(request);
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
                if own_step(&update, &format!("logins/{}/", self.id), &mut self.hidden) {
                    return;
                }
                self.redactor.json(&mut update);
                relative(&mut update, &self.root);
                self.emit(Update::Acp(update));
            }
            (Some("session/request_permission"), Some(id)) => {
                let ask_id = format!("ask-{}", self.shared.outbox.next_seq(&self.id));
                let mut tool_call = msg["params"]["toolCall"].clone();
                self.redactor.json(&mut tool_call);
                relative(&mut tool_call, &self.root);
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
            (None, Some(id))
                if id
                    .as_u64()
                    .is_some_and(|id| self.config_requests.remove(&id)) =>
            {
                let options = &msg["result"]["configOptions"];
                if options.is_array() {
                    let update = json!({ "sessionUpdate": "config_option_update", "configOptions": options });
                    self.emit(Update::Acp(update));
                }
            }
            // Other notifications, and answers nobody waits for (like a late set_mode).
            _ => {}
        }
    }
}

/// Whether `update` is a step on the agent's own files (agy reads its tool list from its home, which
/// sits in the session's login folder, `marker`): plumbing, never a row. Its later updates follow it.
fn own_step(update: &Value, marker: &str, hidden: &mut HashSet<String>) -> bool {
    let Some(id) = update["toolCallId"].as_str() else {
        return false;
    };
    if hidden.contains(id) {
        return true;
    }
    let paths: Vec<&str> = update["locations"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|l| l["path"].as_str())
        .collect();
    let own = !paths.is_empty() && paths.iter().all(|p| p.contains(marker));
    if own {
        hidden.insert(id.to_owned());
    }
    own
}

#[cfg(test)]
mod own_step_tests {
    use super::*;

    #[test]
    fn steps_on_the_agents_own_files_and_their_updates_are_hidden() {
        let marker = "logins/ses_1/";
        let mut hidden = HashSet::new();
        let own = json!({ "sessionUpdate": "tool_call", "toolCallId": "t1",
            "locations": [{ "path": "/m/logins/ses_1/.gemini/antigravity-cli/mcp/lore/notes_read.json" }] });
        assert!(own_step(&own, marker, &mut hidden));
        let done = json!({ "sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed" });
        assert!(own_step(&done, marker, &mut hidden));
        let repo = json!({ "sessionUpdate": "tool_call", "toolCallId": "t2", "locations": [{ "path": "/m/work/ses_1/README.md" }] });
        assert!(!own_step(&repo, marker, &mut hidden));
        let command =
            json!({ "sessionUpdate": "tool_call", "toolCallId": "t3", "kind": "execute" });
        assert!(!own_step(&command, marker, &mut hidden));
    }
}
