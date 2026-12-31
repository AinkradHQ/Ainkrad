//! `ainkrad mcp`: an AI Session's notes tools and its search of past sessions. A stdio MCP server
//! (JSON-RPC 2.0, one message a line) with `notes_search`, `notes_read`, `notes_write` and
//! `record_search`, which call Core's `/runner/lore/*` and `/runner/brain/record` routes with
//! the machine's token and the session's id. The machine starts the agent with it in
//! `session/new.mcpServers` ([`server`]) when the owner allows AI access; Core checks every call.
//!
//! It reads Core's address, its token file and the session from its environment, never from argv.
//! Notes are the owner's private text: nothing here logs, and stdout carries only the protocol.

use std::fs;
use std::io::{BufRead, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

use serde_json::{Value, json};

use crate::join::Core;
use crate::state::State;
use crate::{Error, Result};

mod tools;
use tools::call;
pub(crate) use tools::step;
pub use tools::tools;

/// The server's name in `session/new.mcpServers`: Claude calls its tools `mcp__lore__<tool>`.
pub(crate) const SERVER: &str = "lore";

/// Core's address.
pub const CORE_ENV: &str = "AINKRAD_MCP_CORE_URL";
/// The file that holds the machine's token (0600, removed with the session's agent).
pub const TOKEN_FILE_ENV: &str = "AINKRAD_MCP_TOKEN_FILE";
/// The AI Session the tools work for.
pub const SESSION_ENV: &str = "AINKRAD_MCP_SESSION";

/// The MCP versions spoken, newest first.
const VERSIONS: [&str; 4] = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];

/// A call to Core: method, path and JSON body in; status and JSON answer out (`null` without
/// one), or why it couldn't be made.
pub trait Caller:
    FnMut(&str, &str, Option<&Value>) -> std::result::Result<(u16, Value), String>
{
}
impl<F: FnMut(&str, &str, Option<&Value>) -> std::result::Result<(u16, Value), String>> Caller
    for F
{
}

/// The `session/new.mcpServers` entry for session `session`: `exe mcp`, with Core's address,
/// the path of a token file and the session in its environment, and that file, which goes when
/// it is dropped; `None` when the machine isn't joined. Like git's credential helper, the token
/// is in a 0600 file of the state folder, never in an environment an agent may print.
pub fn server(
    state: &State,
    session: &str,
    exe: &Path,
) -> std::io::Result<Option<(Value, TokenFile)>> {
    let Some(credentials) = state.credentials().ok().flatten() else {
        return Ok(None);
    };
    let folder = state.dir().join("mcp");
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&folder)?;
    let path = folder.join(format!("{session}.token"));
    // A file left by a crash may have another mode: a new one is made.
    let _ = fs::remove_file(&path);
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)?
        .write_all(credentials.token.as_bytes())?;
    let entry = json!({
        "name": SERVER,
        "command": exe,
        "args": ["mcp"],
        "env": [
            { "name": CORE_ENV, "value": credentials.core_url },
            { "name": TOKEN_FILE_ENV, "value": path },
            { "name": SESSION_ENV, "value": session },
        ],
    });
    Ok(Some((entry, TokenFile(path))))
}

/// The notes tools' token file of one session: removed when dropped.
pub struct TokenFile(PathBuf);

impl Drop for TokenFile {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}

/// `ainkrad mcp`: serves stdin and stdout until stdin closes.
pub fn run() -> Result<()> {
    let var = |name: &str| {
        std::env::var(name).map_err(|_| {
            Error::Core(format!(
                "`ainkrad mcp` is started by the machine for an AI Session: {name} isn't set."
            ))
        })
    };
    let (url, file, session) = (var(CORE_ENV)?, var(TOKEN_FILE_ENV)?, var(SESSION_ENV)?);
    let token = fs::read_to_string(&file)
        .map_err(|e| Error::Core(format!("The notes tools' token file can't be read: {e}")))?;
    let token = token.trim();
    let core = Core::new(&url);
    let headers = [("x-ainkrad-session", session.as_str())];
    let call = |method: &str, path: &str, body: Option<&Value>| {
        let (status, text) = core
            .send(method, path, Some(token), &headers, body)
            .map_err(|e| e.to_string())?;
        Ok((status, serde_json::from_str(&text).unwrap_or(Value::Null)))
    };
    serve(std::io::stdin().lock(), std::io::stdout().lock(), call)
        .map_err(|e| Error::Core(format!("The notes tools stopped: {e}")))
}

/// Answers each message of `input` on `out`, one a line, until `input` ends.
pub fn serve(
    input: impl BufRead,
    mut out: impl Write,
    mut core: impl Caller,
) -> std::io::Result<()> {
    for line in input.lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let reply = match serde_json::from_str::<Value>(&line) {
            Ok(msg) => answer(&msg, &mut core),
            Err(_) => Some(failure(Value::Null, -32700, "That isn't JSON.")),
        };
        if let Some(reply) = reply {
            writeln!(out, "{reply}")?;
            out.flush()?;
        }
    }
    Ok(())
}

/// The reply to one message: none for a notification or a response.
fn answer(msg: &Value, core: &mut impl Caller) -> Option<Value> {
    if !msg.is_object() {
        let why = "Send one JSON-RPC 2.0 object a line (batches aren't taken).";
        return Some(failure(Value::Null, -32600, why));
    }
    let id = msg.get("id").cloned();
    if msg["jsonrpc"] != "2.0" {
        // A notification can't be answered, even to say it's wrong.
        return id.map(|id| failure(id, -32600, "Only JSON-RPC 2.0 (\"jsonrpc\": \"2.0\")."));
    }
    let Some(method) = msg["method"].as_str() else {
        // A response to this server needs nothing; a request without a method is invalid.
        let response = msg.get("result").is_some() || msg.get("error").is_some();
        return id
            .filter(|_| !response)
            .map(|id| failure(id, -32600, "A request needs a method."));
    };
    let id = id?;
    let result = match method {
        "initialize" => Ok(initialize(&msg["params"])),
        "ping" => Ok(json!({})),
        "tools/list" => Ok(json!({ "tools": tools() })),
        "tools/call" => call(&msg["params"], core),
        _ => Err((-32601, format!("There is no method `{method}`."))),
    };
    Some(match result {
        Ok(result) => json!({ "jsonrpc": "2.0", "id": id, "result": result }),
        Err((code, message)) => failure(id, code, &message),
    })
}

fn failure(id: Value, code: i64, message: &str) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": message } })
}

fn initialize(params: &Value) -> Value {
    let asked = params["protocolVersion"].as_str();
    let version = asked
        .filter(|v| VERSIONS.contains(v))
        .unwrap_or(VERSIONS[0]);
    json!({
        "protocolVersion": version,
        "capabilities": { "tools": {} },
        "serverInfo": { "name": "ainkrad-lore", "version": env!("CARGO_PKG_VERSION") },
        "instructions": "The owner's notes (Lore), in Markdown. Search before adding a note, read a note before changing it, and send the version you read as base_version: Core merges other changes in, or says where both changed the same lines.",
    })
}
