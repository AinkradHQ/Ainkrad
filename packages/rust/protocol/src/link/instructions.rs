//! What a machine tells every agent at its start, beside the person's own notes: how to branch
//! and commit in its worktrees, to share its plan, and to say when it stops short. Here, not in
//! the machine's code, so Core shows the same words under "What Sessions Are Told".

use super::{SessionStart, StartRepo};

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
pub fn instructions(start: &SessionStart) -> String {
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
            "{text} Start every new branch name with `{prefix}`, before the repo's own naming, \
             like `{prefix}fix/login-redirect`."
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

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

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
            "Start every new branch name with `ahmed/`, before the repo's own naming, like \
             `ahmed/fix/login-redirect`. {PLAN} {STOPPED}"
        )));
    }
}
