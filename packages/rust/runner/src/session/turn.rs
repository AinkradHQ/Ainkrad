//! One turn's prompt, and the small helpers that shape what goes to the agent and back.

use serde_json::{Value, json};

/// One prompt: its text and the images sent with it (`{type: "image", mime_type, data, name}`).
pub(super) struct Turn {
    pub(super) text: String,
    pub(super) images: Vec<Value>,
}

impl Turn {
    /// The ACP prompt blocks (images only when the agent takes them), and the row's attachments:
    /// each image's name and type, never its bytes.
    pub(super) fn blocks(&self, images: bool) -> (Vec<Value>, Vec<Value>) {
        let mut blocks = vec![json!({ "type": "text", "text": self.text })];
        let mut attachments = Vec::new();
        for image in &self.images {
            if images {
                blocks.push(json!({ "type": "image", "mimeType": image["mime_type"], "data": image["data"] }));
            }
            attachments.push(
                json!({ "type": "image", "name": image["name"], "mime_type": image["mime_type"] }),
            );
        }
        (blocks, attachments)
    }
}

/// How a session without a branch is told to make its own, the way a developer on the repo would.
pub(super) fn branching(base: &str) -> String {
    let from = if base == "HEAD" {
        "origin/HEAD".to_owned()
    } else {
        format!("origin/{base}")
    };
    format!(
        "You work in a git worktree that starts detached at {from}. Before you change files, \
         create a branch for the change with `git switch -c <name>`, named the way this repo \
         names branches (see AGENTS.md, CONTRIBUTING.md or recent branches). If it has no rule, \
         use <type>/<short-kebab-summary>, where type is feat, fix, docs, refactor, test, perf \
         or chore, like fix/login-redirect. A separate change gets its own branch, started from \
         {from} with `git switch -c <name> {from}`. Commit on the branch when a piece of work \
         is done, with a Conventional Commits message. Never push and never open pull \
         requests: the person does that from Ainkrad."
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
pub(super) fn relative(value: &mut Value, root: &str) {
    match value {
        Value::String(s) if s.contains(root) => *s = s.replace(root, ""),
        Value::Array(items) => items.iter_mut().for_each(|item| relative(item, root)),
        Value::Object(map) => map.values_mut().for_each(|field| relative(field, root)),
        _ => {}
    }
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
    }

    #[test]
    fn images_become_blocks_and_rows_keep_only_their_names() {
        let turn = Turn {
            text: "Look".into(),
            images: vec![
                json!({ "type": "image", "mime_type": "image/png", "data": "iVBO", "name": "shot.png" }),
            ],
        };
        let (blocks, rows) = turn.blocks(true);
        assert_eq!(
            blocks[1],
            json!({ "type": "image", "mimeType": "image/png", "data": "iVBO" })
        );
        assert_eq!(
            rows,
            vec![json!({ "type": "image", "name": "shot.png", "mime_type": "image/png" })]
        );
        assert_eq!(turn.blocks(false).0.len(), 1);
    }
}
