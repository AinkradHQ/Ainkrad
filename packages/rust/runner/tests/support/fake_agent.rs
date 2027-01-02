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
//! The MCP servers of `session/new` (or `session/load`), if any, are told on stderr (the session's log),
//! by name, command and env (`NAME=value`), as an agent might log them. A prompt `notes: <title>` runs the first one,
//! the notes tools: `notes_search` for the title, `notes_read` of it and a `notes_write` that
//! adds a line, then ends the turn saying what each did.
//!
//! A prompt of more than one text (something was put in front of what the person wrote) is told
//! on stderr too, as `prompt: [..texts]`.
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
    /// The MCP servers of `session/new` or `session/load`.
    mcp: Value,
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
        mcp: json!([]),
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
        if matches!(method, "session/new" | "session/load") {
            self.mcp = msg["params"]["mcpServers"].clone();
            let told: Vec<Value> = self.mcp.as_array().into_iter().flatten().map(|server| {
                let env: Vec<String> = server["env"].as_array().into_iter().flatten().map(|e| {
                    format!("{}={}", e["name"].as_str().unwrap_or_default(), e["value"].as_str().unwrap_or_default())
                }).collect();
                json!({ "name": server["name"], "command": server["command"], "args": server["args"], "env": env })
            }).collect();
            // None says nothing: a probe's error is the log's last line.
            if !told.is_empty() {
                eprintln!("mcpServers: {}", Value::from(told));
            }
        }
        let asked = msg["params"]["prompt"].as_array().into_iter().flatten();
        let texts: Vec<&str> = asked.filter_map(|block| block["text"].as_str()).collect();
        if method == "session/prompt" && texts.len() > 1 {
            eprintln!("prompt: {}", json!(texts));
        }
        let notes = (texts.iter()).find_map(|text| text.strip_prefix("notes: "));
        if method == "session/prompt"
            && let Some(title) = notes
        {
            return self.notes(title.trim(), msg);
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
        } else if method == "session/set_config_option" {
            // As a real agent does: every setting as it is now, the changed one with its new value.
            let mut options = (self.script.iter())
                .map(|line| line.msg["result"]["configOptions"].clone())
                .find(Value::is_array)
                .unwrap_or_else(|| json!([]));
            for option in options.as_array_mut().into_iter().flatten() {
                if option["id"] == msg["params"]["configId"] {
                    option["currentValue"] = msg["params"]["value"].clone();
                }
            }
            self.send(
                &json!({ "jsonrpc": "2.0", "id": id, "result": { "configOptions": options } }),
            );
        } else {
            self.send(&json!({ "jsonrpc": "2.0", "id": id, "result": {} }));
        }
    }

    /// A turn that uses the notes tools on the note titled `title`.
    fn notes(&self, title: &str, msg: &Value) {
        let said = notes::run(&self.mcp[0], title)
            .unwrap_or_else(|e| format!("The notes tools failed: {e}"));
        let session = msg["params"]["sessionId"].clone();
        let chunk = json!({ "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": said } });
        self.send(&json!({ "jsonrpc": "2.0", "method": "session/update", "params": { "sessionId": session, "update": chunk } }));
        self.send(
            &json!({ "jsonrpc": "2.0", "id": msg["id"], "result": { "stopReason": "end_turn" } }),
        );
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

/// An MCP client for the notes tools, as an agent runs one.
mod notes {
    use std::io::{BufRead, BufReader, Write};
    use std::process::{Command, Stdio};

    use serde_json::{Value, json};

    pub fn run(server: &Value, title: &str) -> Result<String, String> {
        let command = server["command"].as_str().ok_or("no MCP server")?;
        let args: Vec<&str> = server["args"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .collect();
        let env = server["env"].as_array().into_iter().flatten().map(|e| {
            (
                e["name"].as_str().unwrap_or_default(),
                e["value"].as_str().unwrap_or_default(),
            )
        });
        let mut child = Command::new(command)
            .args(args)
            .envs(env)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .map_err(|e| e.to_string())?;
        let mut to = child.stdin.take().ok_or("no stdin")?;
        let mut from = BufReader::new(child.stdout.take().ok_or("no stdout")?);
        let mut id = 0;
        let mut ask = |method: &str, params: Value| -> Result<Value, String> {
            id += 1;
            let msg = json!({ "jsonrpc": "2.0", "id": id, "method": method, "params": params });
            writeln!(to, "{msg}").map_err(|e| e.to_string())?;
            if method == "initialize" {
                writeln!(
                    to,
                    "{}",
                    json!({ "jsonrpc": "2.0", "method": "notifications/initialized" })
                )
                .map_err(|e| e.to_string())?;
            }
            let mut line = String::new();
            from.read_line(&mut line).map_err(|e| e.to_string())?;
            let reply: Value = serde_json::from_str(&line).map_err(|e| e.to_string())?;
            Ok(reply["result"].clone())
        };
        let tool = |ask: &mut dyn FnMut(&str, Value) -> Result<Value, String>,
                    name: &str,
                    arguments: Value| {
            let result = ask(
                "tools/call",
                json!({ "name": name, "arguments": arguments }),
            )?;
            let text = result["content"][0]["text"]
                .as_str()
                .unwrap_or_default()
                .to_owned();
            if result["isError"] == true {
                Err(format!("{name}: {text}"))
            } else {
                Ok(text)
            }
        };
        ask(
            "initialize",
            json!({ "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": { "name": "fake-agent", "version": "1" } }),
        )?;
        let tools = ask("tools/list", json!({}))?;
        let names: Vec<&str> = tools["tools"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|t| t["name"].as_str())
            .collect();
        let found = tool(&mut ask, "notes_search", json!({ "query": title }))?;
        let read = tool(&mut ask, "notes_read", json!({ "title": title }))?;
        let field = |key: &str| {
            read.lines()
                .find_map(|l| l.strip_prefix(key))
                .unwrap_or_default()
                .to_owned()
        };
        let (id, version) = (field("id: "), field("version: "));
        let body = read
            .split_once("\n\n")
            .map(|(_, body)| body)
            .unwrap_or_default();
        let wrote = tool(
            &mut ask,
            "notes_write",
            json!({
                "id": id, "base_version": version.parse::<u64>().unwrap_or(0), "body": format!("{body}- added by an AI Session\n"),
            }),
        )?;
        drop(to);
        let _ = child.wait();
        // Titles and versions only: a body never goes into the session's history.
        Ok(format!(
            "Tools: {}. Found {} note(s). Read version {version}. {wrote}",
            names.join(", "),
            found.lines().filter(|l| l.starts_with("- ")).count()
        ))
    }
}
