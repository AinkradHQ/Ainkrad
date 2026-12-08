//! A fake ACP agent for tests: replays a recorded session (`tests/fixtures/*.jsonl`) over stdio,
//! so the machine's session code runs without a real agent or a login.
//!
//! ```sh
//! fake-agent tests/fixtures/claude.jsonl [delay-ms]
//! ```
//!
//! Each script line is `{"dir": "out" | "in", "msg": <JSON-RPC>}`: `out` is what the client
//! sent, `in` what the agent answered. When the client sends a method, the agent skips ahead to
//! the next recorded `out` with that method and plays the `in` lines after it, until the next
//! `out`. Answers carry the client's own request ids. A recorded agent request
//! (`session/request_permission`) waits for the client's reply. `session/cancel` ends the
//! running prompt with `cancelled`. A prompt past the end of the script gets a short reply.
//! A new process starts over, so a later `session/load` finds the recorded restart.
//!
//! An edit the client allows is written, as the agent would: each `diff` of the asking tool call
//! gets its `newText`, at its recorded path moved from the recorded `cwd` to the client's.
//!
//! `delay-ms` (or `FAKE_AGENT_DELAY_MS`) waits that long before each message, to watch a session
//! by eye. The machine clears an agent's environment, so under it use the argument.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::HashMap;
use std::io::{BufRead, Write};
use std::time::Duration;

use serde_json::{Value, json};

struct Line {
    out: bool,
    msg: Value,
}

struct Agent {
    script: Vec<Line>,
    at: usize,
    /// Recorded client request id → the id the client used now.
    ids: HashMap<String, Value>,
    /// The running prompt: its recorded id and its id now.
    prompt: Option<(Value, Value)>,
    delay: Duration,
    /// The client's working folder, from its `session/new` or `session/load`.
    cwd: Option<String>,
    /// The tool call of the permission request waiting for the client's reply.
    asking: Option<Value>,
}

fn main() {
    let path = std::env::args()
        .nth(1)
        .expect("usage: fake-agent <script.jsonl>");
    let text = std::fs::read_to_string(&path).expect("can't read the script");
    let script = text
        .lines()
        .filter(|line| !line.trim().is_empty())
        .map(|line| {
            let line: Value = serde_json::from_str(line).expect("a script line isn't JSON");
            Line {
                out: line["dir"] == "out",
                msg: line["msg"].clone(),
            }
        })
        .collect();
    let delay = std::env::args()
        .nth(2)
        .or_else(|| std::env::var("FAKE_AGENT_DELAY_MS").ok())
        .and_then(|ms| ms.parse().ok())
        .unwrap_or(0);
    let mut agent = Agent {
        script,
        at: 0,
        ids: HashMap::new(),
        prompt: None,
        delay: Duration::from_millis(delay),
        cwd: None,
        asking: None,
    };
    for line in std::io::stdin().lock().lines() {
        let Ok(msg) = serde_json::from_str::<Value>(&line.unwrap_or_default()) else {
            continue;
        };
        agent.take(&msg);
    }
}

impl Agent {
    fn take(&mut self, msg: &Value) {
        let Some(method) = msg["method"].as_str() else {
            let allowed = msg["result"]["outcome"]["optionId"]
                .as_str()
                .is_some_and(|option| option.starts_with("allow"));
            if let Some(tool_call) = self.asking.take().filter(|_| allowed) {
                self.write(&tool_call);
            }
            // The client's reply to a recorded agent request: skip the recorded reply, go on.
            if self
                .script
                .get(self.at)
                .is_some_and(|line| line.out && line.msg.get("method").is_none())
            {
                self.at += 1;
            }
            return self.play();
        };
        if method == "session/cancel" {
            return self.cancel();
        }
        if let Some(cwd) = msg["params"]["cwd"].as_str() {
            self.cwd = Some(cwd.to_owned());
        }
        let found = (self.at..self.script.len())
            .find(|&i| self.script[i].out && self.script[i].msg["method"] == method);
        match found {
            Some(i) => {
                let recorded = self.script[i].msg["id"].clone();
                if let Some(id) = msg.get("id") {
                    self.ids.insert(recorded.to_string(), id.clone());
                    if method == "session/prompt" {
                        self.prompt = Some((recorded, id.clone()));
                    }
                }
                self.at = i + 1;
                self.play();
            }
            None => self.unscripted(method, msg),
        }
    }

    /// Plays the recorded agent lines up to the next client line.
    fn play(&mut self) {
        while let Some(line) = self.script.get(self.at).filter(|line| !line.out) {
            let mut msg = line.msg.clone();
            self.at += 1;
            if msg["method"] == "session/request_permission" {
                self.asking = Some(msg["params"]["toolCall"].clone());
            }
            let answers = msg.get("method").is_none();
            if answers {
                if self
                    .prompt
                    .as_ref()
                    .is_some_and(|(recorded, _)| msg["id"] == *recorded)
                {
                    self.prompt = None;
                }
                if let Some(id) = self.ids.get(&msg["id"].to_string()) {
                    msg["id"] = id.clone();
                }
            }
            self.send(&msg);
        }
    }

    /// Ends the running prompt as `cancelled`, skipping the rest of its recorded turn.
    fn cancel(&mut self) {
        let Some((recorded, id)) = self.prompt.take() else {
            return;
        };
        if let Some(end) = (self.at..self.script.len())
            .find(|&i| !self.script[i].out && self.script[i].msg["id"] == recorded)
        {
            self.at = end + 1;
        }
        self.send(&json!({ "jsonrpc": "2.0", "id": id, "result": { "stopReason": "cancelled" } }));
    }

    /// A method the script has no more of: a prompt gets a short reply, other requests `{}`.
    fn unscripted(&mut self, method: &str, msg: &Value) {
        let Some(id) = msg.get("id") else { return };
        if method == "session/prompt" {
            let session = msg["params"]["sessionId"].clone();
            let chunk = json!({ "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": "Done (end of the recorded script)." } });
            self.send(&json!({ "jsonrpc": "2.0", "method": "session/update", "params": { "sessionId": session, "update": chunk } }));
            self.send(
                &json!({ "jsonrpc": "2.0", "id": id, "result": { "stopReason": "end_turn" } }),
            );
        } else {
            self.send(&json!({ "jsonrpc": "2.0", "id": id, "result": {} }));
        }
    }

    /// Writes the allowed edit's files under the client's working folder.
    fn write(&self, tool_call: &Value) {
        let Some(cwd) = &self.cwd else { return };
        let recorded = self
            .script
            .iter()
            .find_map(|line| line.msg["params"]["cwd"].as_str())
            .unwrap_or("/");
        for diff in tool_call["content"].as_array().into_iter().flatten() {
            let (Some(path), Some(text)) = (diff["path"].as_str(), diff["newText"].as_str()) else {
                continue;
            };
            let Ok(relative) = std::path::Path::new(path).strip_prefix(recorded) else {
                continue;
            };
            let _ = std::fs::write(std::path::Path::new(cwd).join(relative), text);
        }
    }

    fn send(&self, msg: &Value) {
        if !self.delay.is_zero() {
            std::thread::sleep(self.delay);
        }
        let mut out = std::io::stdout().lock();
        // The client went away: nothing left to do.
        if writeln!(out, "{msg}").and_then(|()| out.flush()).is_err() {
            std::process::exit(0);
        }
    }
}
