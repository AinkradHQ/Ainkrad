//! The fake agent (E3-9) speaks ACP like the recorded agents did: the machine's session tests
//! run against it.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::io::{BufRead, BufReader, Write};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc;
use std::time::Duration;

use serde_json::{Value, json};

/// A client end: writes requests, reads what the agent sends, answers its permission asks.
struct Client {
    child: Child,
    stdin: ChildStdin,
    from_agent: mpsc::Receiver<Value>,
    next_id: u64,
}

/// What one request got back.
struct Answer {
    result: Value,
    updates: Vec<Value>,
    asks: usize,
}

impl Client {
    fn start(script: &str) -> Self {
        let mut child = Command::new(env!("CARGO_BIN_EXE_fake-agent"))
            .arg(format!(
                "{}/tests/fixtures/{script}.jsonl",
                env!("CARGO_MANIFEST_DIR")
            ))
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let stdout = child.stdout.take().unwrap();
        let (to_test, from_agent) = mpsc::channel();
        std::thread::spawn(move || {
            for line in BufReader::new(stdout).lines() {
                let _ = to_test.send(serde_json::from_str(&line.unwrap()).unwrap());
            }
        });
        // Ids unlike the recorded ones, so answers must carry ours.
        Self {
            stdin: child.stdin.take().unwrap(),
            child,
            from_agent,
            next_id: 100,
        }
    }

    fn write(&mut self, msg: Value) {
        writeln!(self.stdin, "{msg}").unwrap();
    }

    fn next(&self) -> Value {
        self.from_agent
            .recv_timeout(Duration::from_secs(5))
            .expect("the agent went quiet")
    }

    /// Sends a request and reads until its answer, allowing every permission ask on the way.
    fn request(&mut self, method: &str, params: Value) -> Answer {
        self.request_with(method, params, |client, ask| {
            let option = ask["params"]["options"][0]["optionId"].clone();
            client.write(json!({ "jsonrpc": "2.0", "id": ask["id"], "result": { "outcome": { "outcome": "selected", "optionId": option } } }));
        })
    }

    fn request_with(
        &mut self,
        method: &str,
        params: Value,
        mut on_ask: impl FnMut(&mut Self, &Value),
    ) -> Answer {
        self.next_id += 1;
        let id = self.next_id;
        self.write(json!({ "jsonrpc": "2.0", "id": id, "method": method, "params": params }));
        let (mut updates, mut asks) = (Vec::new(), 0);
        loop {
            let msg = self.next();
            match msg["method"].as_str() {
                Some("session/update") => updates.push(msg["params"]["update"].clone()),
                Some("session/request_permission") => {
                    asks += 1;
                    on_ask(self, &msg);
                }
                Some(_) => {}
                None if msg["id"] == id => {
                    return Answer {
                        result: msg["result"].clone(),
                        updates,
                        asks,
                    };
                }
                None => panic!("an answer to a request we didn't send: {msg}"),
            }
        }
    }

    fn session(&mut self) -> String {
        self.request(
            "initialize",
            json!({ "protocolVersion": 1, "clientCapabilities": {} }),
        );
        let new = self.request(
            "session/new",
            json!({ "cwd": "/work/demo", "mcpServers": [] }),
        );
        new.result["sessionId"].as_str().unwrap().to_owned()
    }
}

impl Drop for Client {
    fn drop(&mut self) {
        let _ = self.child.kill();
    }
}

fn prompt(session: &str, text: &str) -> Value {
    json!({ "sessionId": session, "prompt": [{ "type": "text", "text": text }] })
}

#[test]
fn a_claude_turn_asks_twice_and_ends() {
    let mut agent = Client::start("claude");
    let session = agent.session();
    agent.request(
        "session/set_mode",
        json!({ "sessionId": session, "modeId": "default" }),
    );
    let turn = agent.request("session/prompt", prompt(&session, "Fix it"));
    assert_eq!(turn.result["stopReason"], "end_turn");
    assert_eq!(turn.asks, 2);
    assert!(turn.updates.len() > 30, "{} updates", turn.updates.len());
    assert!(
        turn.updates
            .iter()
            .any(|u| u["sessionUpdate"] == "session_info_update")
    );

    // Past the end of the script, a prompt still gets a short reply.
    let again = agent.request("session/prompt", prompt(&session, "And more"));
    assert_eq!(again.result["stopReason"], "end_turn");
    assert_eq!(
        again.updates[0]["content"]["text"],
        "Done (end of the recorded script)."
    );
}

#[test]
fn a_restarted_agent_loads_the_session() {
    let mut first = Client::start("codex");
    let session = first.session();
    // Not in the script: any other request gets an empty result.
    assert_eq!(
        first
            .request(
                "session/set_mode",
                json!({ "sessionId": session, "modeId": "x" })
            )
            .result,
        json!({})
    );
    assert_eq!(
        first
            .request("session/prompt", prompt(&session, "Hi"))
            .result["stopReason"],
        "end_turn"
    );
    drop(first);

    let mut second = Client::start("codex");
    second.request(
        "initialize",
        json!({ "protocolVersion": 1, "clientCapabilities": {} }),
    );
    let loaded = second.request(
        "session/load",
        json!({ "sessionId": session, "cwd": "/work/demo", "mcpServers": [] }),
    );
    assert!(
        loaded
            .updates
            .iter()
            .any(|u| u["sessionUpdate"] == "user_message_chunk"),
        "the history replays"
    );
}

#[test]
fn cancel_ends_the_turn_while_it_asks() {
    let mut agent = Client::start("claude");
    let session = agent.session();
    // Leave the first ask unanswered and cancel instead.
    let turn = agent.request_with("session/prompt", prompt(&session, "Fix it"), |client, _ask| {
        client.write(json!({ "jsonrpc": "2.0", "method": "session/cancel", "params": { "sessionId": "x" } }));
    });
    assert_eq!(turn.result["stopReason"], "cancelled");
    assert_eq!(turn.asks, 1);
}

#[test]
fn every_recorded_agent_plays_through() {
    for script in ["claude", "codex", "opencode"] {
        let mut agent = Client::start(script);
        let session = agent.session();
        assert_eq!(
            agent
                .request("session/prompt", prompt(&session, "Go"))
                .result["stopReason"],
            "end_turn",
            "{script}"
        );
    }
}
