//! A fake machine for trying sessions before the real one runs agents (E3-5): it joins with the
//! settings `ainkrad machine join` wrote and plays a short scripted session for every start.
//!
//! ```sh
//! AINKRAD_MACHINE_DIR=/tmp/ainkrad-test cargo run --example fake_machine
//! ```
//!
//! On `session.start`: the prompt, a title, then a permission question. On the answer: a reply
//! and, 5 s later, the turn's end. On a prompt: a reply and, 5 s later, the end. On a diff: one changed file.
//! Delete this once `ainkrad machine run` runs real sessions.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::HashMap;

use ainkrad_protocol::link::{Down, Up};
use ainkrad_runner::link::{self, Backoff};
use ainkrad_runner::state::State;
use serde_json::{Value, json};
use tokio::sync::mpsc;

/// How long a turn takes.
const TURN_SECONDS: u64 = 5;

#[tokio::main]
async fn main() {
    let credentials = State::locate()
        .unwrap()
        .credentials()
        .unwrap()
        .expect("join first: ainkrad machine join");
    let (down, mut from_core) = mpsc::channel::<Down>(64);
    let (to_core, up) = mpsc::channel::<Up>(64);
    let hello = || Up::Hello {
        version: "fake".into(),
        platform: "fake".into(),
        agents: vec![],
        sessions: vec![],
    };
    tokio::spawn(async move {
        let stopped = link::run(&credentials, hello, down, up, Backoff::default()).await;
        println!("link stopped: {stopped:?}");
        std::process::exit(0);
    });

    let mut seqs: HashMap<String, u64> = HashMap::new();
    while let Some(frame) = from_core.recv().await {
        let (session, rows): (String, Vec<Value>) = match frame {
            Down::SessionStart(start) => {
                println!("start   {}  \"{}\"", start.session_id, start.prompt);
                let id = start.session_id.to_string();
                (
                    id,
                    vec![
                        json!({ "kind": "user", "data": { "text": start.prompt } }),
                        json!({ "kind": "acp", "data": { "sessionUpdate": "session_info_update", "title": "Fake: fix the login redirect" } }),
                        json!({ "kind": "acp", "data": { "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": "I'll edit src/login.rs." } } }),
                        json!({ "kind": "ask", "data": { "ask_id": "edit-1", "tool_call": { "title": "Edit src/login.rs" }, "options": [
                        { "option_id": "allow", "name": "Allow", "kind": "allow_once" },
                        { "option_id": "reject", "name": "Reject", "kind": "reject_once" }] } }),
                    ],
                )
            }
            Down::SessionAnswer {
                session_id,
                ask_id,
                option_id,
            } => {
                println!("answer  {session_id}  {ask_id} = {option_id}");
                (
                    session_id.to_string(),
                    vec![
                        json!({ "kind": "answer", "data": { "ask_id": ask_id, "option_id": option_id } }),
                        json!({ "kind": "acp", "data": { "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": "Done." } } }),
                        turn_end(),
                    ],
                )
            }
            Down::SessionPrompt {
                session_id, text, ..
            } => {
                println!("prompt  {session_id}  \"{text}\"");
                (
                    session_id.to_string(),
                    vec![
                        json!({ "kind": "user", "data": { "text": text } }),
                        json!({ "kind": "acp", "data": { "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": "Sure." } } }),
                        turn_end(),
                    ],
                )
            }
            Down::SessionDiff { req, session_id } => {
                println!("diff    {session_id}");
                let files = json!({ "files": [{ "path": "src/login.rs", "status": "modified", "patch": "@@ -1 +1 @@\n-redirect(\"/\")\n+redirect(next)" }] });
                to_core
                    .send(Up::Reply {
                        req,
                        ok: true,
                        data: Some(files),
                        error: None,
                    })
                    .await
                    .unwrap();
                continue;
            }
            Down::SessionCancel { session_id } => {
                println!("cancel  {session_id}");
                (
                    session_id.to_string(),
                    vec![json!({ "kind": "turn_end", "data": { "stop_reason": "cancelled" } })],
                )
            }
            Down::SessionEnd { session_id } => {
                println!("end     {session_id}");
                continue;
            }
            other => {
                println!("frame   {other:?}");
                continue;
            }
        };
        let seq = seqs.entry(session.clone()).or_default();
        let events: Vec<_> = rows
            .into_iter()
            .map(|row| {
                *seq += 1;
                (*seq, row)
            })
            .collect();
        // Like a real agent, a turn takes a while: everything but its end goes now, the end after
        // a few seconds, so `working` shows before `waiting`.
        let (now, later): (Vec<_>, Vec<_>) = events
            .into_iter()
            .partition(|(_, row)| row["kind"] != "turn_end");
        let to_core = to_core.clone();
        tokio::spawn(async move {
            for (rows, wait) in [(now, 0), (later, TURN_SECONDS)] {
                if rows.is_empty() {
                    continue;
                }
                tokio::time::sleep(std::time::Duration::from_secs(wait)).await;
                let events = rows
                    .into_iter()
                    .map(|(seq, row)| serde_json::from_value(json!({ "seq": seq, "at": laravel::time::Timestamp::now(), "kind": row["kind"], "data": row["data"] })).unwrap())
                    .collect();
                to_core
                    .send(Up::SessionEvents {
                        session_id: session.clone().into(),
                        events,
                    })
                    .await
                    .unwrap();
            }
        });
    }
}

fn turn_end() -> Value {
    json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn", "usage": { "inputTokens": 1200, "outputTokens": 340 } } })
}
