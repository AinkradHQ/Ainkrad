//! How `run` and `follow` show a session (E4-2): plain lines, no TUI. Each row becomes text to
//! print; the plan is printed again only when it changes. With `live` (a terminal), a running
//! step shows as `▸` and is overwritten in place when it finishes.

use std::collections::HashMap;

use ainkrad_protocol::api::{Ask, AskOption, SessionState, SessionUpdateRow, Update};
use serde_json::Value;

/// Branches grouped by repo, repos in the order they first appear: `api: feat/x · web: feat/y`.
pub fn per_repo<'a>(branches: impl Iterator<Item = (&'a str, &'a str)>) -> String {
    let mut repos: Vec<(&str, Vec<&str>)> = Vec::new();
    for (repo, name) in branches {
        match repos.iter_mut().find(|(seen, _)| *seen == repo) {
            Some((_, names)) => names.push(name),
            None => repos.push((repo, vec![name])),
        }
    }
    let shown: Vec<String> = (repos.iter())
        .map(|(repo, names)| format!("{repo}: {}", names.join(", ")))
        .collect();
    shown.join(" · ")
}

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
            Update::TurnEnd {
                stop_reason, error, ..
            } => match stop_reason.as_str() {
                "end_turn" => self.line(&format!("{} Done", self.paint("■", 32))),
                "cancelled" => self.line(&format!("{} Cancelled", self.paint("■", 33))),
                "error" => self.line(&format!(
                    "{} The agent refused: {}",
                    self.paint("■", 31),
                    error.as_deref().unwrap_or("no reason given")
                )),
                other => self.line(&format!("{} Stopped: {other}", self.paint("■", 33))),
            },
            Update::Note { text } => self.line(&self.paint(text, 2)),
            // A failure is reported once, as the command's error (`work::settled`).
            Update::State { state, .. } => match state {
                SessionState::Interrupted => self.line(&format!(
                    "{} Interrupted: the machine restarted. The next message picks it up again.",
                    self.paint("!", 33)
                )),
                SessionState::Ended => self.line("Session ended."),
                _ => String::new(),
            },
            Update::Branches { repos, .. } if !repos.is_empty() => {
                let made = repos.iter().flat_map(|repo| {
                    let names = repo.names.iter();
                    names.map(|name| (repo.repo.as_str(), name.as_str()))
                });
                let line = per_repo(made);
                if line.is_empty() {
                    line
                } else {
                    self.line(&format!("  Branches: {line}"))
                }
            }
            Update::Branches { current, names, .. } => match (current, names.as_slice()) {
                (_, []) => String::new(),
                (Some(current), [only]) if only == current => {
                    self.line(&format!("  On branch {current}"))
                }
                (current, all) => {
                    let now = current
                        .as_deref()
                        .map(|c| format!(", on {c}"))
                        .unwrap_or_default();
                    self.line(&format!("  Branches: {}{now}", all.join(", ")))
                }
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
pub(crate) mod tests;
