//! How `run` and `follow` show a session (E4-2): plain lines, no TUI. Each row becomes text to
//! print; the plan is printed again only when it changes. With `live` (a terminal), a running
//! step shows as `▸` and is overwritten in place when it finishes.

use std::collections::HashMap;

use ainkrad_protocol::api::{Ask, AskOption, SessionState, SessionUpdateRow, Update};
use serde_json::Value;

/// One tool call, merged from its `tool_call` and `tool_call_update` rows.
#[derive(Default)]
struct Step {
    title: String,
    status: String,
    diff: Option<(usize, usize)>,
    done: bool,
}

/// Turns session rows into terminal text.
#[derive(Default)]
pub struct Renderer {
    color: bool,
    live: bool,
    steps: HashMap<String, Step>,
    plan: Vec<(String, String)>,
    /// The step shown as `▸` on the last line, overwritten when it changes.
    running: Option<String>,
    /// Inside streamed assistant text.
    in_text: bool,
    at_line_start: bool,
    ask: Option<Ask>,
}

impl Renderer {
    /// `color`: ANSI colours. `live`: a terminal, where a running step is redrawn in place.
    pub fn new(color: bool, live: bool) -> Self {
        Self {
            color,
            live,
            at_line_start: true,
            ..Self::default()
        }
    }

    /// The text to print for `row` (often empty).
    pub fn row(&mut self, row: &SessionUpdateRow) -> String {
        match &row.update {
            Update::User { text, .. } => self.line(&format!("› {text}")),
            Update::Acp(update) => self.acp(update),
            Update::Ask(ask) => {
                let keys: Vec<String> = keys(ask)
                    .iter()
                    .map(|(key, option)| format!("[{key}] {}", label(option)))
                    .collect();
                let title = ask.tool_call["title"].as_str().unwrap_or("Allow this step");
                let text = self.line(&format!(
                    "{} {title}?   {}",
                    self.paint("?", 33),
                    keys.join("  ")
                ));
                self.ask = Some(ask.clone());
                text
            }
            Update::Answer { option_id, .. } => {
                let ask = self.ask.take();
                let name = ask
                    .iter()
                    .flat_map(|a| &a.options)
                    .find(|o| &o.option_id == option_id)
                    .map_or(option_id.as_str(), |o| o.name.as_str())
                    .to_owned();
                self.line(&format!("  ↳ {name}"))
            }
            Update::TurnEnd { stop_reason, .. } => match stop_reason.as_str() {
                "end_turn" => self.line(&format!("{} Done", self.paint("■", 32))),
                "cancelled" => self.line(&format!("{} Cancelled", self.paint("■", 33))),
                other => self.line(&format!("{} Stopped: {other}", self.paint("■", 33))),
            },
            Update::State { state, error } => match state {
                SessionState::Failed => self.line(&format!(
                    "{} Failed: {}",
                    self.paint("✗", 31),
                    error.as_deref().unwrap_or("no reason given")
                )),
                SessionState::Interrupted => self.line(&format!(
                    "{} Interrupted: the machine restarted. The next message picks it up again.",
                    self.paint("!", 33)
                )),
                SessionState::Ended => self.line("Session ended."),
                _ => String::new(),
            },
            Update::Gap { from, to } => self.line(&format!(
                "  … {} updates missing",
                to.saturating_sub(*from) + 1
            )),
            Update::Unknown { .. } => String::new(),
        }
    }

    fn acp(&mut self, update: &Value) -> String {
        match update["sessionUpdate"].as_str().unwrap_or_default() {
            "agent_message_chunk" => self.text(update["content"]["text"].as_str().unwrap_or("")),
            "tool_call" | "tool_call_update" => self.step(update),
            "plan" => {
                let plan: Vec<(String, String)> = update["entries"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .map(|e| {
                        let text = e["content"].as_str().unwrap_or_default().to_owned();
                        (text, e["status"].as_str().unwrap_or("pending").to_owned())
                    })
                    .collect();
                if plan == self.plan {
                    return String::new();
                }
                self.plan = plan;
                let mut lines = vec!["  Plan".to_owned()];
                for (text, status) in &self.plan {
                    let mark = match status.as_str() {
                        "completed" => self.paint("✓", 32),
                        "in_progress" => self.paint("▸", 36),
                        _ => self.paint("·", 2),
                    };
                    lines.push(format!("    {mark} {text}"));
                }
                self.line(&lines.join("\n"))
            }
            _ => String::new(),
        }
    }

    /// Streamed assistant text, indented two spaces.
    fn text(&mut self, chunk: &str) -> String {
        let mut out = String::new();
        if !self.in_text {
            out.push_str(&self.close());
            self.in_text = true;
            // The running step is no longer the last line.
            self.running = None;
        }
        for c in chunk.chars() {
            if self.at_line_start && c != '\n' {
                out.push_str("  ");
                self.at_line_start = false;
            }
            out.push(c);
            if c == '\n' {
                self.at_line_start = true;
            }
        }
        out
    }

    fn step(&mut self, update: &Value) -> String {
        let Some(id) = update["toolCallId"].as_str() else {
            return String::new();
        };
        let color = self.color;
        let step = self.steps.entry(id.to_owned()).or_default();
        if let Some(title) = update["title"].as_str() {
            step.title = title.to_owned();
        }
        if let Some(status) = update["status"].as_str() {
            step.status = status.to_owned();
        }
        if let Some(diff) = diff_counts(&update["content"]) {
            step.diff = Some(diff);
        }
        if step.done {
            return String::new();
        }
        let (mark, colour, finished) = match step.status.as_str() {
            "completed" => ("✓", 32, true),
            "failed" => ("✗", 31, true),
            _ => ("▸", 36, false),
        };
        if !finished && !self.live {
            return String::new();
        }
        step.done = finished;
        let diff = step.diff.map_or(String::new(), |(added, removed)| {
            format!("  (+{added} −{removed})")
        });
        let text = format!("  {} {}{diff}", paint(color, mark, colour), step.title);
        // A finished or retitled step that is still the last line is overwritten in place.
        // ponytail: only the last line is redrawn; a ▸ line left above by a parallel step stays.
        let mut out = String::new();
        if self.running.as_deref() == Some(id) {
            out.push_str("\x1b[1A\r\x1b[K");
        } else {
            out.push_str(&self.close());
        }
        self.running = (!finished).then(|| id.to_owned());
        out.push_str(&text);
        out.push('\n');
        out
    }

    /// A whole line, after closing streamed text.
    fn line(&mut self, text: &str) -> String {
        let mut out = self.close();
        self.running = None;
        out.push_str(text);
        out.push('\n');
        out
    }

    /// Ends streamed text with a newline if it didn't end with one.
    fn close(&mut self) -> String {
        let open = self.in_text && !self.at_line_start;
        self.in_text = false;
        self.at_line_start = true;
        if open { "\n".into() } else { String::new() }
    }

    fn paint(&self, text: &str, colour: u8) -> String {
        paint(self.color, text, colour)
    }
}

fn paint(color: bool, text: &str, colour: u8) -> String {
    if color {
        format!("\x1b[{colour}m{text}\x1b[0m")
    } else {
        text.to_owned()
    }
}

/// `(+added, −removed)` lines over the `diff` items of a tool call's content.
fn diff_counts(content: &Value) -> Option<(usize, usize)> {
    let diffs: Vec<&Value> = content
        .as_array()?
        .iter()
        .filter(|c| c["type"] == "diff")
        .collect();
    if diffs.is_empty() {
        return None;
    }
    let mut total = (0, 0);
    for diff in diffs {
        let old: Vec<&str> = diff["oldText"].as_str().unwrap_or("").lines().collect();
        let new: Vec<&str> = diff["newText"].as_str().unwrap_or("").lines().collect();
        // ponytail: line multiset difference, not a real diff; enough for a +/− summary.
        let mut left = old.clone();
        for line in &new {
            match left.iter().position(|l| l == line) {
                Some(i) => {
                    left.remove(i);
                }
                None => total.0 += 1,
            }
        }
        total.1 += left.len();
    }
    Some(total)
}

/// The key that picks each option: `a` allow once, `A` always, `d` deny, `D` deny always; other
/// kinds get `1`, `2`, ….
pub fn keys(ask: &Ask) -> Vec<(char, &AskOption)> {
    let mut extra = ('1'..='9').peekable();
    ask.options
        .iter()
        .filter_map(|option| {
            let key = match option.kind.as_str() {
                "allow_once" => 'a',
                "allow_always" => 'A',
                "reject_once" => 'd',
                "reject_always" => 'D',
                _ => extra.next()?,
            };
            Some((key, option))
        })
        .collect()
}

fn label(option: &AskOption) -> &str {
    match option.kind.as_str() {
        "allow_once" => "allow once",
        "allow_always" => "always",
        "reject_once" => "deny",
        "reject_always" => "deny always",
        _ => &option.name,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const FIXTURE: &str = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../packages/rust/runner/tests/fixtures/claude.jsonl"
    );

    /// The first turn of the recorded Claude session, as Core stores it: the prompt, each ACP
    /// update, each ask answered "allow once", then the turn's end.
    fn recorded_turn() -> Vec<SessionUpdateRow> {
        let mut rows = Vec::new();
        for line in std::fs::read_to_string(FIXTURE).unwrap().lines() {
            let record: Value = serde_json::from_str(line).unwrap();
            let msg = &record["msg"];
            let params = &msg["params"];
            let mut push = |kind: &str, data: Value| {
                let seq = rows.len() as u64 + 1;
                rows.push(
                    serde_json::from_value(
                        json!({ "seq": seq, "at": "2026-12-04T14:24:00Z", "kind": kind, "data": data }),
                    )
                    .unwrap(),
                );
            };
            match (record["dir"].as_str(), msg["method"].as_str()) {
                (Some("out"), Some("session/prompt")) => {
                    push("user", json!({ "text": params["prompt"][0]["text"] }));
                }
                (Some("in"), Some("session/update")) => push("acp", params["update"].clone()),
                (Some("in"), Some("session/request_permission")) => {
                    let options: Vec<Value> = params["options"]
                        .as_array()
                        .unwrap()
                        .iter()
                        .map(|o| json!({ "option_id": o["optionId"], "name": o["name"], "kind": o["kind"] }))
                        .collect();
                    let ask_id = params["toolCall"]["toolCallId"].clone();
                    push(
                        "ask",
                        json!({ "ask_id": ask_id, "tool_call": params["toolCall"], "options": options }),
                    );
                    push(
                        "answer",
                        json!({ "ask_id": ask_id, "option_id": "allow-once" }),
                    );
                }
                (Some("in"), None) if msg["id"] == 4 => {
                    push(
                        "turn_end",
                        json!({ "stop_reason": msg["result"]["stopReason"] }),
                    );
                    break;
                }
                _ => {}
            }
        }
        rows
    }

    fn render(rows: &[SessionUpdateRow], live: bool) -> String {
        let mut renderer = Renderer::new(false, live);
        rows.iter().map(|row| renderer.row(row)).collect()
    }

    /// Compares with `tests/snapshots/<name>.txt`; `AINKRAD_SNAPSHOTS=update` rewrites it.
    fn snapshot(name: &str, text: &str) {
        let path = format!("{}/tests/snapshots/{name}.txt", env!("CARGO_MANIFEST_DIR"));
        if std::env::var("AINKRAD_SNAPSHOTS").as_deref() == Ok("update") {
            std::fs::write(&path, text).unwrap();
        }
        let want = std::fs::read_to_string(&path)
            .unwrap_or_else(|_| panic!("no {path}: run with AINKRAD_SNAPSHOTS=update"));
        assert_eq!(
            text, want,
            "{name} changed; if on purpose, run with AINKRAD_SNAPSHOTS=update"
        );
    }

    #[test]
    fn a_recorded_claude_turn_renders_as_steps_text_and_asks() {
        snapshot("claude-turn", &render(&recorded_turn(), false));
    }

    #[test]
    fn the_plan_is_printed_again_only_when_it_changes() {
        let plan = |statuses: [&str; 3]| -> SessionUpdateRow {
            let entries: Vec<Value> = ["Find where the redirect is built", "Change the default path", "Run the tests"]
                .iter()
                .zip(statuses)
                .map(|(content, status)| json!({ "content": content, "priority": "medium", "status": status }))
                .collect();
            serde_json::from_value(
                json!({ "seq": 1, "at": "2026-12-04T14:24:00Z", "kind": "acp",
                "data": { "sessionUpdate": "plan", "entries": entries } }),
            )
            .unwrap()
        };
        let rows = [
            plan(["in_progress", "pending", "pending"]),
            plan(["in_progress", "pending", "pending"]),
            plan(["completed", "in_progress", "pending"]),
        ];
        snapshot("plan", &render(&rows, false));
    }

    #[test]
    fn a_running_step_is_overwritten_when_it_finishes_on_a_terminal() {
        let row = |data: Value| -> SessionUpdateRow {
            serde_json::from_value(
                json!({ "seq": 1, "at": "2026-12-04T14:24:00Z", "kind": "acp", "data": data }),
            )
            .unwrap()
        };
        let rows = [
            row(
                json!({ "sessionUpdate": "tool_call", "toolCallId": "t1", "title": "Reading src/lib.rs", "status": "in_progress" }),
            ),
            row(
                json!({ "sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed" }),
            ),
        ];
        assert_eq!(
            render(&rows, true),
            "  ▸ Reading src/lib.rs\n\x1b[1A\r\x1b[K  ✓ Reading src/lib.rs\n"
        );
        assert_eq!(render(&rows, false), "  ✓ Reading src/lib.rs\n");

        // Text printed after the ▸ line: the finished step goes below it, not over it.
        let rows = [
            rows[0].clone(),
            row(
                json!({ "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": "Looking." } }),
            ),
            rows[1].clone(),
        ];
        assert_eq!(
            render(&rows, true),
            "  ▸ Reading src/lib.rs\n  Looking.\n  ✓ Reading src/lib.rs\n"
        );
    }

    #[test]
    fn asks_are_answered_by_key() {
        let ask: Ask = serde_json::from_value(json!({ "ask_id": "a", "tool_call": {}, "options": [
            { "option_id": "y", "name": "Yes", "kind": "allow_once" },
            { "option_id": "all", "name": "Always", "kind": "allow_always" },
            { "option_id": "n", "name": "No", "kind": "reject_once" },
            { "option_id": "x", "name": "Something else", "kind": "other" } ] }))
        .unwrap();
        let keys: Vec<(char, &str)> = keys(&ask)
            .iter()
            .map(|(k, o)| (*k, o.option_id.as_str()))
            .collect();
        assert_eq!(keys, [('a', "y"), ('A', "all"), ('d', "n"), ('1', "x")]);
    }

    #[test]
    fn edits_count_added_and_removed_lines() {
        let content =
            json!([{ "type": "diff", "oldText": "# demo\n", "newText": "# demo\n\nHello!\n" }]);
        assert_eq!(diff_counts(&content), Some((2, 0)));
        assert_eq!(diff_counts(&json!([{ "type": "content" }])), None);
    }
}
