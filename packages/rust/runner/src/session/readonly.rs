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
/// hooks, CI, editor and agent settings, agent instructions, and what a package manager or a
/// build runs. An edit to one is never the plain edit it looks like. Lower case: names are
/// compared without their case, as the Mac's disk does.
// ponytail: a list of names. A manifest that only lists what to build or fetch (`Cargo.toml`,
// `go.mod`, a lockfile) isn't on it: an edit there runs nothing until a command does, and a
// command always asks.
const RUNS_BY_ITSELF: &[&str] = &[
    ".git",
    ".gitmodules",
    ".gitattributes",
    ".githooks",
    ".husky",
    ".pre-commit-config.yaml",
    ".pre-commit-config.yml",
    "lefthook.yml",
    "lefthook.yaml",
    ".lefthook.yml",
    ".lefthook.yaml",
    ".github",
    ".gitlab",
    ".gitlab-ci.yml",
    ".circleci",
    ".buildkite",
    ".travis.yml",
    ".drone.yml",
    "azure-pipelines.yml",
    "bitbucket-pipelines.yml",
    ".claude",
    "claude.md",
    "claude.local.md",
    ".codex",
    "agents.md",
    "agents.override.md",
    ".agents",
    ".agent",
    ".gemini",
    "gemini.md",
    ".opencode",
    "opencode.json",
    "opencode.jsonc",
    ".cursor",
    ".cursorrules",
    ".windsurf",
    ".windsurfrules",
    ".clinerules",
    ".mcp.json",
    ".vscode",
    ".devcontainer",
    "package.json",
    ".npmrc",
    ".yarnrc",
    ".yarnrc.yml",
    ".pnpmfile.cjs",
    "composer.json",
    ".cargo",
    "build.rs",
    "pyproject.toml",
    "setup.py",
    "setup.cfg",
    "conftest.py",
    "noxfile.py",
    "tox.ini",
    "package.swift",
    "mise.toml",
    ".mise.toml",
    "build.gradle",
    "build.gradle.kts",
    "settings.gradle",
    "settings.gradle.kts",
    "gemfile",
    "rakefile",
    "makefile",
    "gnumakefile",
    "justfile",
    "taskfile.yml",
    "taskfile.yaml",
    "docker-compose.yml",
    "docker-compose.yaml",
    "compose.yml",
    "compose.yaml",
    ".netrc",
    "id_rsa",
    "id_dsa",
    "id_ecdsa",
    "id_ed25519",
];
/// How the names with variants start (`.env.local`, `Dockerfile.dev`), and how keys, included
/// makefiles and the settings a build tool runs (`vite.config.js`) end.
const STARTS: &[&str] = &[
    ".env",
    "dockerfile",
    "jenkinsfile",
    ".woodpecker",
    "credentials",
    "secrets",
];
const ENDS: &[&str] = &[
    ".pem",
    ".key",
    ".p12",
    ".pfx",
    ".mk",
    ".config.js",
    ".config.cjs",
    ".config.mjs",
    ".config.ts",
    ".config.cts",
    ".config.mts",
];

/// Whether the step in a `session/request_permission` is an edit of files that are all inside
/// `root` (the session's worktree) and none of them one that runs by itself or holds secrets.
/// Only a tool whose own input names its one file counts: a patch may move or delete a file its
/// request doesn't name, so it asks, and so do deleting and moving.
// ponytail: what the request names is believed (its input's path, its locations, its diffs). An
// agent whose edit touches a file it doesn't name isn't caught here; the worktree's checkpoint
// still takes back what stayed inside it.
pub(super) fn edits_inside(tool_call: &Value, root: &str) -> bool {
    if tool_call["kind"] != "edit" {
        return false;
    }
    let root = Path::new(root);
    let Ok(real_root) = std::fs::canonicalize(root) else {
        return false;
    };
    let input = &tool_call["rawInput"];
    let own: Vec<&Value> = ["path", "file_path", "filePath", "notebook_path"]
        .into_iter()
        .map(|key| &input[key])
        .filter(|path| !path.is_null())
        .collect();
    let listed = |list: &str| tool_call[list].as_array().into_iter().flatten();
    let locations = listed("locations").map(|location| &location["path"]);
    let diffs = listed("content")
        .filter(|content| content["type"] == "diff")
        .map(|diff| &diff["path"]);
    // A path that isn't text is one nobody checked.
    !own.is_empty()
        && (own.into_iter().chain(locations).chain(diffs)).all(|path| {
            (path.as_str()).is_some_and(|path| plain_file_inside(path, root, &real_root))
        })
}

/// Whether `path` names a file under the worktree by plain folder names: no `..`, no symlink
/// on the way or at its end (a link may lead out, or to a file that runs by itself), and no
/// name that runs by itself. A file that isn't there yet is fine: the edit makes it.
fn plain_file_inside(path: &str, root: &Path, real_root: &Path) -> bool {
    if path.starts_with('~') || path.contains("://") {
        return false;
    }
    let path = root.join(path);
    let Ok(under) = (path.strip_prefix(root)).or_else(|_| path.strip_prefix(real_root)) else {
        return false;
    };
    let (mut at, mut there, mut names) = (real_root.to_owned(), true, 0);
    for part in under.components() {
        let Component::Normal(name) = part else {
            return false;
        };
        // A letter outside ASCII can be one the disk reads as an ASCII one (`ſ` as `s`).
        let Some(name) = name.to_str().filter(|name| name.is_ascii()) else {
            return false;
        };
        if runs_by_itself(name) {
            return false;
        }
        at.push(name);
        names += 1;
        if there {
            match std::fs::symlink_metadata(&at) {
                Ok(found) if found.is_symlink() => return false,
                Ok(_) => {}
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => there = false,
                Err(_) => return false,
            }
        }
    }
    names > 0
}

fn runs_by_itself(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    RUNS_BY_ITSELF.contains(&name.as_str())
        || STARTS.iter().any(|start| name.starts_with(start))
        || ENDS.iter().any(|end| name.ends_with(end))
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
        let dir = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(dir.path().join("src")).unwrap();
        std::fs::create_dir_all(dir.path().join("docs")).unwrap();
        std::fs::write(dir.path().join("src/greet.py"), "x").unwrap();
        std::fs::write(dir.path().join("AGENTS.md"), "x").unwrap();
        let link = |to: &str, name: &str| {
            std::os::unix::fs::symlink(to, dir.path().join(name)).unwrap();
        };
        link(outside.path().to_str().unwrap(), "out");
        link("../AGENTS.md", "docs/guide.md");
        link("/nowhere/new", "dangling");
        let root = format!("{}/", dir.path().display());
        let edit = |path: &str| json!({ "kind": "edit", "rawInput": { "file_path": path }, "locations": [{ "path": path }] });
        let inside = format!("{root}src/greet.py");
        for plain in [
            inside.as_str(),
            "src/greet.py",
            "src/new/deep/a.rs",
            "notes.txt",
        ] {
            assert!(edits_inside(&edit(plain), &root), "{plain} is a plain edit");
        }
        let git_hook = format!("{root}.git/hooks/pre-commit");
        for asks in [
            "/etc/hosts",
            "../ses_2/src/a.rs",
            "docs/../src/greet.py",
            "~/.zshrc",
            "",
            ".",
            "file:///etc/hosts",
            // Through a link: out of the folder, to a file that runs by itself, to nowhere.
            "out/.zshenv",
            "docs/guide.md",
            "dangling",
            git_hook.as_str(),
            "src/.GIT/config",
            ".github/workflows/ci.yml",
            "AGENTS.md",
            "AGENT\u{17f}.md",
            "web/package.json",
            ".claude/settings.json",
            "opencode.json",
            ".env.local",
            ".cargo/config.toml",
            "Makefile",
            "Jenkinsfile",
            "Dockerfile.dev",
            "composer.json",
            ".mcp.json",
            "deploy/server.pem",
            "web/vite.config.ts",
            "Package.swift",
            "id_ed25519",
        ] {
            assert!(!edits_inside(&edit(asks), &root), "{asks} asks");
        }
        // One path outside is enough, in its locations or in its diff.
        let two = json!({ "kind": "edit", "rawInput": { "file_path": "src/a.rs" }, "locations": [{ "path": "/etc/hosts" }] });
        assert!(!edits_inside(&two, &root));
        let diff = json!({ "kind": "edit", "rawInput": { "file_path": "src/a.rs" },
            "content": [{ "type": "diff", "path": "Makefile", "newText": "x" }] });
        assert!(!edits_inside(&diff, &root));
        let unreadable = json!({ "kind": "edit", "rawInput": { "file_path": "src/a.rs" }, "locations": [{ "path": 7 }] });
        assert!(!edits_inside(&unreadable, &root));
        // A patch names its files only as places: what it does to them isn't said, so it asks.
        let patch = json!({ "kind": "edit", "locations": [{ "path": "src/greet.py" }] });
        assert!(!edits_inside(&patch, &root));
        assert!(!edits_inside(
            &json!({ "kind": "edit", "rawInput": {} }),
            &root
        ));
        // Deleting, moving and running are never plain edits, and nothing is in a folder that
        // isn't there.
        for kind in ["delete", "move", "execute", "other"] {
            let step = json!({ "kind": kind, "rawInput": { "file_path": "src/a.rs" } });
            assert!(!edits_inside(&step, &root), "{kind} asks");
        }
        assert!(!edits_inside(&edit("src/a.rs"), "/s/work/ses_1/"));
    }
}
