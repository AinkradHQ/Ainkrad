//! Between turns: the wait for the next prompt, the work an agent leaves running beyond a turn
//! (a command in the background, a turn it starts itself after a wake-up), and what its last
//! words ask of the person.
//!
//! Claude's adapter reports that work as `async_task_*` updates to a client that says it takes
//! them ([`capabilities`]). Without them a session read "Ready" while its tests still ran, its
//! machine read "0 of 4 busy", and its agent was stopped after ten idle minutes with the command
//! it had left running (2027-01-01 walk).

use std::collections::VecDeque;
use std::sync::Arc;

use ainkrad_protocol::api::{Needs, NeedsKind, SessionState, Update};
use serde_json::{Value, json};

use super::{Command, Heard, Session, Stop, Turn};

/// How long a Ready session keeps its agent running before it stops it.
const IDLE: std::time::Duration = std::time::Duration::from_secs(10 * 60);
/// How long after its background work ends a session still counts as working: a command that
/// ends wakes the agent, which starts its next turn a moment later. Without the wait the session
/// read "Ready" in between, and Core told the person it had finished.
const SETTLE: std::time::Duration = std::time::Duration::from_secs(3);
/// How much of the agent's latest message is kept: its end is what asks.
const WORDS: usize = 4096;
/// The longest line kept as what a session needs.
const LINE: usize = 200;

/// What this client takes beyond plain ACP: the adapter's updates on work that outlives a turn.
/// An agent that doesn't know the key skips it.
pub(super) fn capabilities() -> Value {
    json!({ "_meta": { "jetbrains": { "air": { "version": 1, "capabilities": ["asyncTasks"] } } } })
}

/// What the agent's last words ask of the person: the line it was told to end with ("Needs
/// you: …", "Blocked: …"), else a last line that is a question.
// ponytail: only the last line is read, and a question is told by its mark. An answer that asks
// in its middle reads as done; a model could judge the whole answer (the decision maker).
pub(super) fn needs(words: &str) -> Option<Needs> {
    let last = words
        .lines()
        .map(str::trim)
        .rfind(|line| !line.is_empty())?;
    let line = last.trim_matches(|c: char| "*_`> ".contains(c));
    let cut = |text: &str| match text.char_indices().nth(LINE) {
        Some((end, _)) => format!("{}…", text[..end].trim_end()),
        None => text.to_owned(),
    };
    for (mark, kind) in [
        ("needs you:", NeedsKind::Question),
        ("blocked:", NeedsKind::Blocked),
    ] {
        let told = line
            .get(..mark.len())
            .filter(|start| start.eq_ignore_ascii_case(mark));
        if told.is_some() {
            let text = line[mark.len()..].trim_matches(|c: char| "*_` ".contains(c));
            let text = cut(if text.is_empty() { line } else { text });
            return Some(Needs { kind, text });
        }
    }
    line.ends_with('?').then(|| Needs {
        kind: NeedsKind::Question,
        text: cut(line),
    })
}

impl Session {
    /// Keeps the end of what the agent says.
    pub(super) fn heard_words(&mut self, text: &str) {
        self.words.push_str(text);
        if self.words.len() > 2 * WORDS {
            let mut start = self.words.len() - WORDS;
            while !self.words.is_char_boundary(start) {
                start += 1;
            }
            self.words.drain(..start);
        }
    }

    /// The adapter opened or closed a piece of work that outlives the turn.
    pub(super) fn heard_background(&mut self, kind: &str, update: &Value) {
        let Some(task) = update["asyncTaskId"].as_str() else {
            return;
        };
        let over = matches!(
            update["state"].as_str(),
            Some("completed" | "failed" | "stopped")
        );
        match kind {
            "async_task_spawned" => {
                self.background.insert(task.to_owned());
            }
            "async_task_state_update" if over => {
                self.background.remove(task);
            }
            _ => {}
        }
    }

    /// Stops what the agent left running: Stop always ends a working session. The set empties
    /// at once, so a task whose end is never reported can't hold the session in "working".
    pub(super) async fn stop_background(&mut self) {
        for task in std::mem::take(&mut self.background) {
            let params = json!({ "sessionId": self.meta.acp_id, "asyncTaskId": task });
            let _ = self.agent.request("_session/async_task/stop", params).await;
        }
    }

    /// A turn is over. With work still running the session keeps working; else it waits, and
    /// says what the agent's last words ask of the person.
    pub(super) async fn turn_ended(&mut self, stop_reason: String, usage: Option<Value>) {
        let busy = !self.background.is_empty();
        let needs = (!busy && stop_reason == "end_turn")
            .then(|| needs(&self.words))
            .flatten();
        self.emit(Update::TurnEnd {
            stop_reason,
            usage,
            error: None,
            login_id: None,
            busy,
            needs,
        });
        self.branches().await;
        self.set_state(if busy {
            SessionState::Working
        } else {
            SessionState::Waiting
        });
    }

    /// Between turns: waits for the next prompt, still taking what the agent sends. Gives its slot
    /// up when another session waits for one, or after `IDLE`: each idle agent held 100+ MB, and a
    /// small machine swapped (2026-12-25 walk). The next prompt resumes it. Never while work it
    /// left running goes on: stopping the agent would stop that too.
    pub(super) async fn idle(&mut self) -> Result<Turn, Stop> {
        let mut deadline = tokio::time::Instant::now() + IDLE;
        // The work it left running just ended: when that counts, and how the row says it ended.
        let mut ending: Option<(tokio::time::Instant, &str)> = None;
        loop {
            if let Some(login) = self.switch.take() {
                return Err(Stop::Switch(login, VecDeque::new()));
            }
            let shared = Arc::clone(&self.shared);
            let had = !self.background.is_empty();
            let quiet = !had && ending.is_none();
            let heard = tokio::select! {
                heard = self.hear() => heard,
                () = shared.park.notified(), if quiet => {
                    if shared.take_request() {
                        return Err(Stop::Parked);
                    }
                    continue;
                }
                () = tokio::time::sleep_until(deadline), if quiet => return Err(Stop::Parked),
                () = tokio::time::sleep_until(ending.map_or(deadline, |(at, _)| at)), if ending.is_some() => {
                    let reason = ending.take().map_or("end_turn", |(_, reason)| reason);
                    self.turn_ended(reason.to_owned(), None).await;
                    deadline = tokio::time::Instant::now() + IDLE;
                    continue;
                }
            };
            let stopped = matches!(heard, Heard::Core(Some(Command::Cancel)));
            match heard {
                Heard::Core(None) => return Err(Stop::Ended),
                Heard::Core(Some(Command::Prompt(turn))) => return Ok(turn),
                Heard::Core(Some(command)) => self.command(command).await,
                Heard::Agent(None) => return Err(Stop::Failed("The agent stopped.".into())),
                Heard::Agent(Some(msg)) => self.take_from_agent(msg).await,
            }
            match (had, !self.background.is_empty()) {
                // The agent started work of its own, like a turn after a wake-up. Within `SETTLE`
                // of the last one, Core still has it as working.
                (false, true) => {
                    self.words.clear();
                    if ending.take().is_none() {
                        self.emit(Update::State {
                            state: SessionState::Working,
                            error: None,
                            login_id: None,
                        });
                        self.set_state(SessionState::Working);
                    }
                }
                // The last of it is over. A person's Stop ends it now; else the agent gets a
                // moment to start on what the ended work tells it.
                (true, false) => {
                    let now = tokio::time::Instant::now();
                    ending = Some(if stopped {
                        (now, "cancelled")
                    } else {
                        (now + SETTLE, "end_turn")
                    });
                }
                _ => {}
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn asks(words: &str) -> Option<(NeedsKind, String)> {
        needs(words).map(|needs| (needs.kind, needs.text))
    }

    #[test]
    fn the_last_line_says_what_the_session_needs() {
        let told = "Two things are open.\n\n**Needs you:** where the sync runs from, and whether mobile deploys.\n";
        assert_eq!(
            asks(told),
            Some((
                NeedsKind::Question,
                "where the sync runs from, and whether mobile deploys.".into()
            ))
        );
        assert_eq!(
            asks("I stopped.\nBlocked: Docker isn't running on this machine."),
            Some((
                NeedsKind::Blocked,
                "Docker isn't running on this machine.".into()
            ))
        );
        assert_eq!(
            asks("The port is taken.\n\nShould I move ours to 5436?"),
            Some((NeedsKind::Question, "Should I move ours to 5436?".into()))
        );
        // A question earlier in the answer, or a report, is a finished turn.
        assert_eq!(
            asks("Why did it fail? The port was taken.\n\nFixed and tested."),
            None
        );
        assert_eq!(asks(""), None);
        let long = format!("Needs you: {}", "é".repeat(300));
        assert_eq!(
            asks(&long).map(|(_, text)| text.chars().count()),
            Some(LINE + 1)
        );
    }
}
