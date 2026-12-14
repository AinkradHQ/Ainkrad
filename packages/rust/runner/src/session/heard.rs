//! What a running session hears at any point of a turn: Core's commands and what its agent
//! sends.

use ainkrad_protocol::api::{Ask, AskOption, SessionState, Update};
use serde_json::{Value, json};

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
