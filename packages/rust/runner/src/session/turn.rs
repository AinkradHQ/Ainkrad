//! One turn's prompt, and the small helpers that shape what goes to the agent and back.

use std::sync::Arc;

use ainkrad_protocol::api::Update;
use ainkrad_protocol::link::{BranchesReply, SessionStart, StartRepo};
use serde_json::{Value, json};

use super::Session;

/// One prompt: its text, and the images and files sent with it
/// (`{type: "image" | "file", mime_type, data, name}`).
pub(super) struct Turn {
    pub(super) text: String,
    pub(super) attachments: Vec<Value>,
}

/// What an agent takes in a prompt besides text (ACP `promptCapabilities`).
#[derive(Clone, Copy, Default)]
pub(super) struct Takes {
    /// `image`: pictures.
    pub(super) images: bool,
    /// `embeddedContext`: a file's own bytes, which a PDF needs.
    pub(super) files: bool,
}

impl Turn {
    /// The ACP prompt blocks, the row's attachments (each one's name and type, never its bytes),
    /// and what to tell the person when the agent can't take some of them. A text file is
    /// written into the prompt, which every agent reads.
    pub(super) fn blocks(&self, takes: Takes) -> (Vec<Value>, Vec<Value>, Option<String>) {
        let mut blocks = vec![json!({ "type": "text", "text": self.text })];
        let mut rows = Vec::new();
        let (mut no_images, mut no_pdfs) = (false, false);
        for item in &self.attachments {
            let (kind, mime, data) = (&item["type"], &item["mime_type"], &item["data"]);
            let name = item["name"].as_str().unwrap_or("file");
            if kind == "image" {
                match takes.images {
                    true => blocks.push(json!({ "type": "image", "mimeType": mime, "data": data })),
                    false => no_images = true,
                }
            } else if mime == "application/pdf" {
                // Not a `file:` address: nothing of that name is on the machine's disk.
                let plain = |c: char| !(c.is_ascii_alphanumeric() || "._-".contains(c));
                let uri = format!("attachment:{}", name.replace(plain, "_"));
                match takes.files {
                    true => blocks.push(json!({ "type": "resource", "resource": { "uri": uri, "mimeType": mime, "blob": data } })),
                    false => no_pdfs = true,
                }
            } else if let Some(text) = text(data) {
                let fence = fence(&text);
                let text = format!("Attached file {name}:\n\n{fence}\n{text}\n{fence}");
                blocks.push(json!({ "type": "text", "text": text }));
            }
            rows.push(json!({ "type": kind, "name": item["name"], "mime_type": mime }));
        }
        let cant = match (no_images, no_pdfs) {
            (true, true) => "see images or read PDFs",
            (true, false) => "see images",
            (false, true) => "read PDFs",
            (false, false) => return (blocks, rows, None),
        };
        let note = format!("This agent can't {cant}, so they were left out.");
        (blocks, rows, Some(note))
    }
}

/// A text file's words from its base64. `None`: it isn't base64, which Core refuses.
fn text(data: &Value) -> Option<String> {
    use base64::Engine;
    let bytes = base64::engine::general_purpose::STANDARD.decode(data.as_str()?);
    Some(String::from_utf8_lossy(&bytes.ok()?).into_owned())
}

/// A code fence no line of `text` can close: one backtick longer than its longest run, and at
/// least four, so the file's own fences stay inside it.
fn fence(text: &str) -> String {
    let longest = text.split(|c| c != '`').map(str::len).max().unwrap_or(0);
    "`".repeat(longest.max(3) + 1)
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
                        bases,
                        repos,
                    } = heard;
                    self.emit(Update::Branches {
                        current,
                        names,
                        bases,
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
/// How the agent says it stopped short: Ainkrad files the session under "Needs you", not as done.
const STOPPED: &str = "When you stop because you need the person's answer, end your message with \
                       one line that starts \"Needs you:\" and says what you need. When something \
                       outside your reach blocks you, end it with one line that starts \
                       \"Blocked:\" and says what would unblock you.";
/// What the agent never does: the person pushes from Ainkrad.
const NO_PUSH: &str = "Never push and never open pull requests: the person does that from Ainkrad.";

/// What every session is told: to share its plan with the plan tool, to say when it stops short,
/// and, without a branch, to make its own the way a developer on each repo would.
pub(super) fn instructions(start: &SessionStart) -> String {
    match branch_instructions(start) {
        Some(text) => format!("{text} {PLAN} {STOPPED}"),
        None => format!("{PLAN} {STOPPED}"),
    }
}

/// Nothing for a session without a repo, or one started on a new branch of its own.
fn branch_instructions(start: &SessionStart) -> Option<String> {
    // A branch to start on is for a single repo; across repos each worktree starts detached.
    let on_a_branch = start.repos.len() < 2 && start.branch.is_some();
    let text = match start.repos.as_slice() {
        _ if on_a_branch => None,
        [] => start.repo_url.as_ref().map(|_| branching(&start.base)),
        [one] => Some(match &one.start {
            Some(branch) => continuing(branch),
            None => branching(one.base.as_deref().unwrap_or(&start.base)),
        }),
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

/// For a worktree that starts on a branch origin already has: the agent goes on with it.
fn continuing(branch: &str) -> String {
    format!(
        "You work in a git worktree on the branch `{branch}`, which origin already has: go on \
         with it. Commit on it when a piece of work is done, with a Conventional Commits \
         message, and make no other branch unless the person asks for a separate change. {NO_PUSH}"
    )
}

fn branching_across(repos: &[StartRepo], base: &str, focus: Option<&str>) -> String {
    let folders: Vec<String> = repos
        .iter()
        .map(|repo| match &repo.start {
            Some(branch) => format!(
                "`{}/` (on the branch `{branch}`, which origin already has: go on with it \
                 there, without a new branch)",
                repo.name
            ),
            None => {
                let from = origin(repo.base.as_deref().unwrap_or(base));
                format!("`{}/` (detached at {from})", repo.name)
            }
        })
        .collect();
    let focus = focus
        .map(|repo| format!(" The task is mainly about `{repo}/`."))
        .unwrap_or_default();
    format!(
        "You work in a folder that holds one git worktree per repo of the project: {}. Each is \
         its own repo: run git inside its folder. Before you change files in a detached repo, \
         create a branch there with `git switch -c <name>`, named the way that repo names branches (see \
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
        let sees = Takes {
            images: true,
            files: false,
        };
        let (blocks, rows, note) = turn.blocks(sees);
        assert_eq!(
            blocks[1],
            json!({ "type": "image", "mimeType": "image/png", "data": "iVBO" })
        );
        assert_eq!(
            rows,
            vec![json!({ "type": "image", "name": "shot.png", "mime_type": "image/png" })]
        );
        assert_eq!(note, None);
        let (blocks, _, note) = turn.blocks(Takes::default());
        assert_eq!(blocks.len(), 1);
        assert_eq!(
            note.as_deref(),
            Some("This agent can't see images, so they were left out.")
        );
    }

    #[test]
    fn a_text_file_is_written_into_the_prompt_and_a_pdf_needs_an_agent_that_takes_files() {
        let turn = Turn {
            text: "Read".into(),
            attachments: vec![
                json!({ "type": "file", "mime_type": "text/markdown", "data": "IyBQbGFu", "name": "plan.md" }),
                json!({ "type": "file", "mime_type": "application/pdf", "data": "JVBE", "name": "the spec.pdf" }),
            ],
        };
        let reads = Takes {
            images: false,
            files: true,
        };
        let (blocks, rows, note) = turn.blocks(reads);
        assert_eq!(
            blocks[1]["text"],
            "Attached file plan.md:\n\n````\n# Plan\n````"
        );
        assert_eq!(
            blocks[2],
            json!({ "type": "resource", "resource": { "uri": "attachment:the_spec.pdf", "mimeType": "application/pdf", "blob": "JVBE" } })
        );
        assert_eq!(
            rows[1],
            json!({ "type": "file", "name": "the spec.pdf", "mime_type": "application/pdf" })
        );
        assert_eq!(note, None);
        // A file with a fence of its own can't end the one around it and pass as the person's words.
        let fenced = Turn {
            text: "Go".into(),
            attachments: vec![
                json!({ "type": "file", "mime_type": "text/markdown", "data": "YGBgYApoaQ==", "name": "a.md" }),
            ],
        };
        assert_eq!(
            fenced.blocks(reads).0[1]["text"],
            "Attached file a.md:\n\n`````\n````\nhi\n`````"
        );
        // Any agent reads the text file; without files the PDF stays out, and the person is told.
        let (blocks, rows, note) = turn.blocks(Takes::default());
        assert_eq!((blocks.len(), rows.len()), (2, 2));
        assert_eq!(
            note.as_deref(),
            Some("This agent can't read PDFs, so they were left out.")
        );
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
        assert_eq!(
            instructions(&start(json!([]), Some("fix/a"))),
            format!("{PLAN} {STOPPED}")
        );
        // A repo that starts on a branch origin already has: the agent goes on with it.
        let on = json!([{ "name": "web", "url": "w", "start": "feat/cache" }]);
        let text = instructions(&start(on, None));
        assert!(text.starts_with("You work in a git worktree on the branch `feat/cache`"));
        assert!(!text.contains("git switch -c"), "{text}");
        let beside = json!([{ "name": "api", "url": "a" }, { "name": "web", "url": "w", "start": "feat/cache" }]);
        let text = instructions(&start(beside, None));
        assert!(
            text.contains("`api/` (detached at origin/main), `web/` (on the branch `feat/cache`")
        );
        let mut prefixed = start(json!([]), None);
        prefixed.branch_prefix = Some("ahmed/".into());
        assert!(instructions(&prefixed).ends_with(&format!(
            "Start every branch name with `ahmed/`, like `ahmed/fix/login-redirect`. {PLAN} {STOPPED}"
        )));
    }
}
