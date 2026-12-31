//! Which permission asks are only looking: those are allowed without asking the person, even in
//! Manual mode. Anything unclear still asks, and so does a look outside the session's worktree.
//! And which only edit files inside it: Core may answer those for a person who is away.

use std::path::{Component, Path, PathBuf};

use serde_json::Value;

/// Whether the step in a `session/request_permission` only reads inside `root` (the session's
/// worktree): a read or search step whose paths are all in it, or a shell command made only of
/// read-only programs, with no redirection or substitution, whose paths are all in it.
pub(super) fn only_reads(tool_call: &Value, root: &str) -> bool {
    let root = Path::new(root);
    let input = &tool_call["rawInput"];
    match tool_call["kind"].as_str() {
        Some("read" | "search") => {
            let locations = tool_call["locations"].as_array().into_iter().flatten();
            // A glob's pattern can name a folder of its own (`/etc/*`); a search's regex rarely
            // starts like a path, and asks when it does.
            let pattern = input["pattern"]
                .as_str()
                .filter(|pattern| pattern.starts_with(['/', '~']) || pattern.contains(".."));
            [&input["path"], &input["file_path"]]
                .into_iter()
                .chain(locations.map(|location| &location["path"]))
                .filter_map(Value::as_str)
                .chain(pattern)
                .all(|path| inside(path, root, root))
        }
        Some("execute") => {
            let cwd = input["cwd"].as_str().unwrap_or_default();
            inside(cwd, root, root)
                && input["command"]
                    .as_str()
                    .is_some_and(|command| command_only_reads(command, root, root.join(cwd)))
        }
        _ => false,
    }
}

/// Folders and files that run by themselves or tell an agent what to do: git's own folder and
/// hooks, CI, editor and agent settings, agent instructions, package scripts, secrets. An edit
/// to one is never the plain edit it looks like.
const RUNS_BY_ITSELF: [&str; 28] = [
    ".git",
    ".github",
    ".gitlab-ci.yml",
    ".circleci",
    ".husky",
    ".pre-commit-config.yaml",
    "lefthook.yml",
    ".claude",
    ".codex",
    ".gemini",
    ".cursor",
    ".cursorrules",
    ".opencode",
    ".agents",
    ".vscode",
    ".mcp.json",
    "agents.md",
    "claude.md",
    "gemini.md",
    "package.json",
    ".npmrc",
    ".cargo",
    "makefile",
    "justfile",
    "build.rs",
    "dockerfile",
    ".gitmodules",
    ".gitattributes",
];

/// Whether the step in a `session/request_permission` is an edit of files that are all inside
/// `root` (the session's worktree) and none of them one that runs by itself or holds secrets.
/// Deleting and moving ask: only an edit names every file it touches.
// ponytail: the files are the ones the tool call names (its input's path and its locations). An
// agent whose edit touches a file it doesn't name isn't caught here; the worktree's checkpoint
// still takes it back.
pub(super) fn edits_inside(tool_call: &Value, root: &str) -> bool {
    if tool_call["kind"] != "edit" {
        return false;
    }
    let root = Path::new(root);
    let input = &tool_call["rawInput"];
    let locations = tool_call["locations"].as_array().into_iter().flatten();
    let paths: Vec<&str> = [&input["path"], &input["file_path"], &input["notebook_path"]]
        .into_iter()
        .chain(locations.map(|location| &location["path"]))
        .filter_map(Value::as_str)
        .collect();
    !paths.is_empty()
        && paths
            .iter()
            .all(|path| inside(path, root, root) && !runs_by_itself(path))
}

fn runs_by_itself(path: &str) -> bool {
    Path::new(path).components().any(|part| {
        let name = part.as_os_str().to_string_lossy().to_lowercase();
        RUNS_BY_ITSELF.contains(&name.as_str()) || name.starts_with(".env")
    })
}

/// `git status && ls -la | grep x`: every part a read-only program, every path in `root`.
fn command_only_reads(command: &str, root: &Path, cwd: PathBuf) -> bool {
    // ponytail: a short allow-list; anything it doesn't know asks, as before.
    // Dropping errors is the one redirection that writes nothing.
    let command = command.replace("2>/dev/null", "");
    // Redirection, substitution, brace expansion and escapes make the shell read a path the words
    // don't show (`cat </etc/x`, `cat {/etc/x,y}`, `cat \/etc/x`).
    if command.contains(['>', '<', '`', '$', '{', '\\', '\n']) {
        return false;
    }
    // Where each part may run: a `cd` might fail, or run in a pipe's subshell, so the folders
    // before it stay possible too.
    let mut cwds = vec![cwd];
    for part in command.split(['|', ';', '&']).map(str::trim) {
        let words: Vec<&str> = part
            .split_whitespace()
            .map(|word| word.trim_matches(['\'', '"']))
            .collect();
        match words.as_slice() {
            [] => {}
            // `cd -` goes back to where the shell was before: unknown here.
            ["cd", to] if !to.starts_with('-') => {
                if !cwds.iter().all(|cwd| inside(to, root, cwd)) {
                    return false;
                }
                let moved: Vec<PathBuf> = cwds.iter().map(|cwd| cwd.join(to)).collect();
                cwds.extend(moved);
                cwds.sort();
                cwds.dedup();
                // ponytail: many `cd`s ask instead of tracking every folder they could leave.
                if cwds.len() > 16 {
                    return false;
                }
            }
            [program, args @ ..] => {
                let reads_inside =
                    |cwd: &PathBuf| args.iter().all(|arg| arg_inside(arg, root, cwd));
                if !part_only_reads(program, args) || !cwds.iter().all(reads_inside) {
                    return false;
                }
            }
        }
    }
    true
}

/// An argument as a path: a flag's `=value`, or the word itself. A flag with a path glued on
/// (`-f/etc/x`) asks.
fn arg_inside(arg: &str, root: &Path, cwd: &Path) -> bool {
    match arg.strip_prefix('-') {
        Some(flag) => match flag.split_once('=') {
            Some((_, value)) => inside(value, root, cwd),
            None => !flag.contains(['/', '~']),
        },
        None => inside(arg, root, cwd),
    }
}

/// Whether `path`, read from `cwd`, stays in `root`: never `~`, no `..` out of it, and, when it
/// exists, no symlink out of it either.
fn inside(path: &str, root: &Path, cwd: &Path) -> bool {
    if path.starts_with('~') {
        return false;
    }
    let mut resolved = PathBuf::new();
    for part in cwd.join(path).components() {
        match part {
            Component::CurDir => {}
            Component::ParentDir => {
                if !resolved.pop() {
                    return false;
                }
            }
            part => resolved.push(part),
        }
    }
    let real_root = std::fs::canonicalize(root).unwrap_or_else(|_| root.to_owned());
    resolved.starts_with(root)
        && std::fs::canonicalize(&resolved)
            .ok()
            .is_none_or(|real| real.starts_with(&real_root))
}

fn part_only_reads(program: &str, args: &[&str]) -> bool {
    // Flags that make a looking program write a file or run another one.
    let writes = |flags: &[&str]| {
        args.iter()
            .any(|arg| flags.iter().any(|flag| arg.starts_with(flag)))
    };
    match program {
        "pwd" | "ls" | "cat" | "head" | "tail" | "wc" | "grep" | "file" | "stat" | "du"
        | "which" | "echo" | "basename" | "dirname" | "true" => true,
        "rg" => !writes(&["--pre"]),
        "sort" => !writes(&["-o", "--output", "--compress-program"]),
        "find" => !writes(&["-exec", "-ok", "-delete", "-fprint", "-fls"]),
        "git" => {
            matches!(
                args.first().copied(),
                Some("status" | "log" | "diff" | "show" | "ls-files" | "rev-parse" | "blame")
            ) && !writes(&["--output", "--ext-diff", "-o"])
        }
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::{edits_inside, only_reads};
    use serde_json::json;

    const ROOT: &str = "/s/work/ses_1/";

    fn shell(command: &str) -> serde_json::Value {
        json!({ "kind": "execute", "rawInput": { "command": command } })
    }

    #[test]
    fn looking_runs_and_changing_asks() {
        for reads in [
            "git status",
            "ls -la",
            "cat src/greet.py",
            "cat /s/work/ses_1/src/greet.py",
            "cd ainkrad-sandbox && git log --oneline | head -5",
            "grep -rn shout . | wc -l",
            "find . -name '*.py'",
            "cd ainkrad-sandbox && git status --short | head; ls; cat AGENTS.md 2>/dev/null || true",
        ] {
            assert!(only_reads(&shell(reads), ROOT), "{reads} only reads");
        }
        for changes in [
            "rm -rf build",
            "git commit -m x",
            "git branch -D main",
            "cat a > b",
            "cat a 2>/dev/null > b",
            "echo $(rm x)",
            "find . -delete",
            "python3 -m unittest",
            "ls; rm x",
            "ls\nrm x",
            "git diff --output=x",
            "sort -o x y",
            "sort --compress-program=sh x",
            "rg --pre sh x",
            "find . -fprint0 x",
        ] {
            assert!(!only_reads(&shell(changes), ROOT), "{changes} asks");
        }
        assert!(only_reads(&json!({ "kind": "read" }), ROOT));
        assert!(!only_reads(&json!({ "kind": "edit" }), ROOT));
        assert!(!only_reads(&json!({ "kind": "execute" }), ROOT));
    }

    #[test]
    fn looking_outside_the_worktree_asks() {
        for outside in [
            "cat ~/.ssh/id_rsa",
            "cat /etc/passwd",
            "cd /tmp && ls",
            "cd .. && ls",
            "cat ../ses_2/a.rs",
            "cat src/../../ses_2/a.rs",
            "ls /s/work/ses_10",
            "cd",
            "cd -",
            "grep --file=/etc/passwd x",
            "grep -f/etc/passwd x",
            "cd src || cat ../x",
            "cat </etc/passwd",
            "cat {/etc/passwd,x}",
            r"cat \/etc/passwd",
        ] {
            assert!(!only_reads(&shell(outside), ROOT), "{outside} asks");
        }
        let read = |path: &str| json!({ "kind": "read", "rawInput": { "file_path": path }, "locations": [{ "path": path }] });
        assert!(only_reads(&read("/s/work/ses_1/src/a.rs"), ROOT));
        assert!(!only_reads(&read("/etc/passwd"), ROOT));
        assert!(!only_reads(&read("~/.ssh/id_rsa"), ROOT));
        let search = json!({ "kind": "search", "rawInput": { "path": "/s/work" } });
        assert!(!only_reads(&search, ROOT));
        let glob = json!({ "kind": "search", "rawInput": { "pattern": "/etc/*" } });
        assert!(!only_reads(&glob, ROOT));
        let grep = json!({ "kind": "search", "rawInput": { "pattern": "fn main", "path": ROOT } });
        assert!(only_reads(&grep, ROOT));
        let elsewhere =
            json!({ "kind": "execute", "rawInput": { "command": "ls", "cwd": "/tmp" } });
        assert!(!only_reads(&elsewhere, ROOT));
    }

    #[test]
    fn a_symlink_out_of_the_worktree_asks() {
        let root = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        std::fs::write(outside.path().join("secret"), "x").unwrap();
        std::fs::write(root.path().join("mine"), "x").unwrap();
        std::os::unix::fs::symlink(outside.path(), root.path().join("out")).unwrap();
        let root = format!("{}/", root.path().display());
        assert!(only_reads(&shell("cat mine"), &root));
        assert!(!only_reads(&shell("cat out/secret"), &root));
        assert!(!only_reads(&shell("cd out && ls"), &root));
    }

    #[test]
    fn only_a_plain_edit_inside_the_worktree_is_one_core_may_answer() {
        let edit = |path: &str| json!({ "kind": "edit", "rawInput": { "file_path": path }, "locations": [{ "path": path }] });
        for plain in [
            "/s/work/ses_1/src/greet.py",
            "src/greet.py",
            "docs/../src/a.rs",
        ] {
            assert!(edits_inside(&edit(plain), ROOT), "{plain} is a plain edit");
        }
        for asks in [
            "/etc/hosts",
            "../ses_2/src/a.rs",
            "~/.zshrc",
            "/s/work/ses_1/.git/hooks/pre-commit",
            ".github/workflows/ci.yml",
            "AGENTS.md",
            "web/package.json",
            ".claude/settings.json",
            ".env.local",
            ".cargo/config.toml",
            "Makefile",
            ".mcp.json",
        ] {
            assert!(!edits_inside(&edit(asks), ROOT), "{asks} asks");
        }
        // One path outside is enough, and so is no path at all.
        let two = json!({ "kind": "edit", "rawInput": { "file_path": "src/a.rs" }, "locations": [{ "path": "/etc/hosts" }] });
        assert!(!edits_inside(&two, ROOT));
        assert!(!edits_inside(
            &json!({ "kind": "edit", "rawInput": {} }),
            ROOT
        ));
        // Deleting, moving and running are never plain edits.
        for kind in ["delete", "move", "execute", "other"] {
            let step = json!({ "kind": kind, "rawInput": { "file_path": "src/a.rs" } });
            assert!(!edits_inside(&step, ROOT), "{kind} asks");
        }
    }
}
