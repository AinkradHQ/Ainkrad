//! One turn's prompt, and the small helpers that shape what goes to the agent and back.

use std::sync::Arc;

use ainkrad_protocol::api::Update;
use ainkrad_protocol::link::{BranchesReply, SessionStart, StartRepo};
use serde_json::{Value, json};

use super::Session;

/// One prompt: its text and the attachments sent with it (`{type: "image" | "file", mime_type, data, name}`).
pub(super) struct Turn {
    pub(super) text: String,
    pub(super) attachments: Vec<Value>,
}

impl Turn {
    /// The ACP prompt blocks, and the row's attachments: each one's name and type, never its bytes.
    /// An image goes in only when the agent takes images; a text file is written into the prompt as text,
    /// for any agent; a PDF goes in only when the agent takes embedded context.
    pub(super) fn blocks(&self, images: bool, embedded: bool) -> (Vec<Value>, Vec<Value>) {
        let mut blocks = vec![json!({ "type": "text", "text": self.text })];
        let mut attachments = Vec::new();
        for item in &self.attachments {
            let name = item["name"].as_str().unwrap_or("file");
            let block = match (item["type"].as_str(), item["mime_type"].as_str()) {
                (Some("image"), _) => images.then(|| {
                    json!({ "type": "image", "mimeType": item["mime_type"], "data": item["data"] })
                }),
                (Some("file"), Some("application/pdf")) => embedded.then(|| {
                    json!({ "type": "resource", "resource": {
                        "uri": format!("file:///attachments/{}", safe(name)),
                        "mimeType": item["mime_type"],
                        "blob": item["data"],
                    } })
                }),
                (Some("file"), _) => decoded(item).map(|text| {
                    json!({ "type": "text", "text": format!("File {name}:\n\n````\n{text}\n````") })
                }),
                _ => None,
            };
            blocks.extend(block);
            attachments.push(json!({ "type": item["type"], "name": item["name"], "mime_type": item["mime_type"] }));
        }
        (blocks, attachments)
    }

    /// What to tell the person when the agent can't take something that was sent.
    pub(super) fn unseen(&self, images: bool, embedded: bool) -> Option<&'static str> {
        let sent = |is: fn(&Value) -> bool| self.attachments.iter().any(is);
        let blind = !images && sent(|item| item["type"] == "image");
        let no_pdf = !embedded && sent(|item| item["mime_type"] == "application/pdf");
        match (blind, no_pdf) {
            (true, true) => Some("This agent can't see images or read PDFs, so it gets the rest."),
            (true, false) => Some("This agent can't see images, so it gets the text only."),
            (false, true) => Some("This agent can't read PDFs, so it gets the rest."),
            (false, false) => None,
        }
    }
}

/// A file's text: its base64 decoded, with anything that isn't UTF-8 replaced.
fn decoded(item: &Value) -> Option<String> {
    use base64::Engine;
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(item["data"].as_str()?)
        .ok()?;
    Some(String::from_utf8_lossy(&bytes).into_owned())
}

/// A file name that is safe in a `file:` URI.
fn safe(name: &str) -> String {
    name.chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || "._-".contains(c) {
                c
            } else {
                '_'
            }
        })
        .collect()
}

impl Session {
    /// Tells Core the branches the agent made and the one checked out, when they changed.
    pub(super) async fn branches(&mut self) {
        let shared = Arc::clone(&self.shared);
        let id = self.id.to_string();
        match tokio::task::spawn_blocking(move || shared.workspace.branches(&id)).await {
            Ok(Ok(heard)) => {
                if self.shared.said_branches(self.id.as_str(), heard.clone()) {
                    let BranchesReply {
                        current,
                        names,
                        repos,
                    } = heard;
                    self.emit(Update::Branches {
                        current,
                        names,
                        repos,
                    });
                }
            }
            Ok(Err(error)) => tracing::warn!(session = %self.id, %error, "no branches"),
            Err(_) => {}
        }
    }

    /// A snapshot of the files before a turn, to rewind to; none when git can't take one.
    pub(super) async fn checkpoint(&self) -> Option<String> {
        let shared = Arc::clone(&self.shared);
        let id = self.id.to_string();
        match tokio::task::spawn_blocking(move || shared.workspace.checkpoint(&id)).await {
            Ok(Ok(commit)) => Some(commit),
            Ok(Err(error)) => {
                tracing::warn!(session = %self.id, %error, "no checkpoint");
                None
            }
            Err(_) => None,
        }
    }
}

/// The fallback branch naming, for a repo that has no rule of its own.
const NAMING: &str = "use <type>/<short-kebab-summary>, where type is feat, fix, docs, refactor, \
                      test, perf or chore, like fix/login-redirect";
/// Ainkrad draws the agent's plan updates as a card with progress; a plan written as text stays text.
const PLAN: &str = "When a task has more than one step, share your plan with your plan tool \
                    (TodoWrite or the plan update), not only as text: Ainkrad shows it as a plan \
                    card with progress.";
/// What the agent never does: the person pushes from Ainkrad.
const NO_PUSH: &str = "Never push and never open pull requests: the person does that from Ainkrad.";

/// What every session is told: to share its plan with the plan tool, and, without a branch, to make
/// its own the way a developer on each repo would.
pub(super) fn instructions(start: &SessionStart) -> String {
    match branch_instructions(start) {
        Some(text) => format!("{text} {PLAN}"),
        None => PLAN.to_owned(),
    }
}

/// Nothing for a session without a repo, or one started on a branch.
fn branch_instructions(start: &SessionStart) -> Option<String> {
    // A branch to start on is for a single repo; across repos each worktree starts detached.
    let on_a_branch = start.repos.len() < 2 && start.branch.is_some();
    let text = match start.repos.as_slice() {
        _ if on_a_branch => None,
        [] => start.repo_url.as_ref().map(|_| branching(&start.base)),
        [one] => Some(branching(one.base.as_deref().unwrap_or(&start.base))),
        many => Some(branching_across(many, &start.base, start.focus.as_deref())),
    }?;
    Some(match &start.branch_prefix {
        Some(prefix) => format!(
            "{text} Start every branch name with `{prefix}`, like `{prefix}fix/login-redirect`."
        ),
        None => text,
    })
}

fn origin(base: &str) -> String {
    if base == "HEAD" {
        "origin/HEAD".to_owned()
    } else {
        format!("origin/{base}")
    }
}

fn branching(base: &str) -> String {
    let from = origin(base);
    format!(
        "You work in a git worktree that starts detached at {from}. Before you change files, \
         create a branch for the change with `git switch -c <name>`, named the way this repo \
         names branches (see AGENTS.md, CONTRIBUTING.md or recent branches). If it has no rule, \
         {NAMING}. A separate change gets its own branch, started from {from} with \
         `git switch -c <name> {from}`. Commit on the branch when a piece of work is done, with \
         a Conventional Commits message. {NO_PUSH}"
    )
}

fn branching_across(repos: &[StartRepo], base: &str, focus: Option<&str>) -> String {
    let folders: Vec<String> = repos
        .iter()
        .map(|repo| {
            let from = origin(repo.base.as_deref().unwrap_or(base));
            format!("`{}/` (detached at {from})", repo.name)
        })
        .collect();
    let focus = focus
        .map(|repo| format!(" The task is mainly about `{repo}/`."))
        .unwrap_or_default();
    format!(
        "You work in a folder that holds one git worktree per repo of the project: {}. Each is \
         its own repo: run git inside its folder. Before you change files in a repo, create a \
         branch there with `git switch -c <name>`, named the way that repo names branches (see \
         its AGENTS.md, CONTRIBUTING.md or recent branches). If it has no rule, {NAMING}. \
         Branch only in the repos you change. Commit on each branch when a piece of work is \
         done, with a Conventional Commits message. {NO_PUSH}{focus}",
        folders.join(", ")
    )
}

/// The mode ids in a `session/new` or `session/load` answer (`modes.availableModes`); empty when it lists none.
pub(super) fn mode_ids(answer: &Value) -> Vec<String> {
    answer["modes"]["availableModes"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|mode| mode["id"].as_str().map(str::to_owned))
        .collect()
}

/// Every string in `value` with the worktree `root` taken out, so `/…/work/ses_1/src/a.rs` reads `src/a.rs`.
/// A command's leading `cd <worktree> && ` goes too, and the bare worktree reads `.` (2026-12-25 walk:
/// steps showed the machine's work path).
pub(super) fn relative(value: &mut Value, root: &str) {
    let bare = root.trim_end_matches('/');
    match value {
        Value::String(s) if !bare.is_empty() && s.contains(bare) => {
            let cd = format!("cd {bare} && ");
            let rest = s.strip_prefix(&cd).unwrap_or(s);
            *s = dot(&rest.replace(root, ""), bare);
        }
        Value::Array(items) => items.iter_mut().for_each(|item| relative(item, root)),
        Value::Object(map) => map.values_mut().for_each(|field| relative(field, root)),
        _ => {}
    }
}

/// `text` with each whole `bare` path read as `.`, but not a sibling it starts (`/s/ses_1` in
/// `/s/ses_10` or `/s/ses_1.bak`).
fn dot(text: &str, bare: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find(bare) {
        let after = &rest[at + bare.len()..];
        let names_on = (after.chars().next())
            .is_some_and(|c| c.is_alphanumeric() || matches!(c, '_' | '-' | '.'));
        out.push_str(&rest[..at]);
        out.push_str(if names_on { bare } else { "." });
        rest = after;
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_read_from_the_repo_root() {
        let mut update = json!({ "title": "Read /s/work/ses_1/src/a.rs", "locations": [{ "path": "/s/work/ses_1/b.rs" }],
            "content": [{ "type": "diff", "path": "/elsewhere/c.rs" }] });
        relative(&mut update, "/s/work/ses_1/");
        assert_eq!(update["title"], "Read src/a.rs");
        assert_eq!(update["locations"][0]["path"], "b.rs");
        assert_eq!(update["content"][0]["path"], "/elsewhere/c.rs");
        let mut command =
            json!({ "title": "cd /s/work/ses_1 && ls /s/work/ses_1/src /s/work/ses_1" });
        relative(&mut command, "/s/work/ses_1/");
        assert_eq!(command["title"], "ls src .");
        let mut siblings = json!("ls /s/work/ses_10/x /s/work/ses_1.bak '/s/work/ses_1'");
        relative(&mut siblings, "/s/work/ses_1/");
        assert_eq!(siblings, "ls /s/work/ses_10/x /s/work/ses_1.bak '.'");
    }

    #[test]
    fn images_become_blocks_and_rows_keep_only_their_names() {
        let turn = Turn {
            text: "Look".into(),
            attachments: vec![
                json!({ "type": "image", "mime_type": "image/png", "data": "iVBO", "name": "shot.png" }),
            ],
        };
        let (blocks, rows) = turn.blocks(true, false);
        assert_eq!(
            blocks[1],
            json!({ "type": "image", "mimeType": "image/png", "data": "iVBO" })
        );
        assert_eq!(
            rows,
            vec![json!({ "type": "image", "name": "shot.png", "mime_type": "image/png" })]
        );
        assert_eq!(turn.blocks(false, false).0.len(), 1);
    }

    #[test]
    fn files_become_text_or_resources_by_what_the_agent_takes() {
        let turn = Turn {
            text: "Read".into(),
            attachments: vec![
                json!({ "type": "file", "mime_type": "text/plain", "data": "aGkgdGhlcmU=", "name": "n.txt" }),
                json!({ "type": "file", "mime_type": "application/pdf", "data": "JVBE", "name": "my doc.pdf" }),
            ],
        };
        let (blocks, rows) = turn.blocks(false, true);
        assert_eq!(blocks.len(), 3);
        assert!(blocks[1]["text"].as_str().unwrap().contains("hi there"));
        assert_eq!(
            blocks[2]["resource"]["uri"],
            "file:///attachments/my_doc.pdf"
        );
        assert_eq!(blocks[2]["resource"]["blob"], "JVBE");
        assert_eq!(
            rows[1],
            json!({ "type": "file", "name": "my doc.pdf", "mime_type": "application/pdf" })
        );
        // Without embedded context only the PDF is left out, and the person is told.
        assert_eq!(turn.blocks(false, false).0.len(), 2);
        assert_eq!(
            turn.unseen(false, false),
            Some("This agent can't read PDFs, so it gets the rest.")
        );
        assert_eq!(turn.unseen(false, true), None);
    }

    #[test]
    fn the_instructions_name_each_repos_folder() {
        let start = |repos: serde_json::Value, branch: Option<&str>| -> SessionStart {
            serde_json::from_value(json!({ "session_id": "ses_1", "agent": "codex", "base": "main",
                "prompt": "Go", "repo_url": "u", "branch": branch, "repos": repos, "focus": "web" }))
            .unwrap()
        };
        let across =
            json!([{ "name": "api", "url": "a" }, { "name": "web", "url": "w", "base": "dev" }]);
        let text = instructions(&start(across.clone(), Some("ignored")));
        assert!(text.contains("`api/` (detached at origin/main), `web/` (detached at origin/dev)"));
        assert!(text.contains("mainly about `web/`."), "{text}");
        let single = instructions(&start(json!([]), None));
        assert!(
            single.starts_with("You work in a git worktree that starts detached at origin/main.")
        );
        assert_eq!(instructions(&start(json!([]), Some("fix/a"))), PLAN);
        let mut prefixed = start(json!([]), None);
        prefixed.branch_prefix = Some("ahmed/".into());
        assert!(instructions(&prefixed).ends_with(&format!(
            "Start every branch name with `ahmed/`, like `ahmed/fix/login-redirect`. {PLAN}"
        )));
    }
}
