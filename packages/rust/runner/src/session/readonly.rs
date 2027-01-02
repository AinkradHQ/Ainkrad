//! Which permission asks are only looking: those are allowed without asking the person, in every
//! mode. Anything unclear still asks, and so does a look outside the session's worktree.
//! And which only edit files inside it: Core may answer those for a person who is away.

use std::path::{Component, Path, PathBuf};

use ainkrad_protocol::api::AskPart;
use serde_json::Value;

mod command;

/// Whether the step in a `session/request_permission` only reads inside `root` (the session's
/// worktree): a read or search step whose paths are all in it, or a shell command made only of
/// read-only programs, with no redirection or substitution, whose paths are all in it. Asking
/// GitHub (`gh pr view`) counts as looking too.
pub(super) fn only_reads(tool_call: &Value, root: &str) -> bool {
    let root = Path::new(root);
    let input = &tool_call["rawInput"];
    let looks = matches!(tool_call["kind"].as_str(), Some("read" | "search"));
    // An agent may call a shell command a read (`cat a.rs`): it is checked as the command it is.
    if tool_call["kind"] == "execute" || (looks && !input["command"].is_null()) {
        let cwd = input["cwd"].as_str().unwrap_or_default();
        return inside(cwd, root, root)
            && input["command"]
                .as_str()
                .is_some_and(|command| command::only_reads(command, root, root.join(cwd)));
    }
    let locations = tool_call["locations"].as_array().into_iter().flatten();
    let named: Vec<&Value> = (["path", "file_path", "filePath", "notebook_path"].into_iter())
        .map(|key| &input[key])
        .chain(locations.map(|location| &location["path"]))
        .filter(|path| !path.is_null())
        .collect();
    let mut elsewhere = Vec::new();
    places(input, &mut elsewhere);
    // A read names what it reads; a search that names no folder looks through the one it runs in.
    // A path that isn't text is one nobody checked.
    looks
        && (tool_call["kind"] == "search" || !named.is_empty())
        && (named.into_iter())
            .all(|path| path.as_str().is_some_and(|path| inside(path, root, root)))
        && elsewhere.into_iter().all(|path| inside(path, root, root))
}

/// Every text in a step's input that could name a place outside the folder, under whatever name
/// its agent gives it: one that starts at the top or at home, or climbs. A glob's pattern can
/// name a folder of its own (`/etc/*`); a search's regex rarely starts like a path, and asks when
/// it does.
// ponytail: a path under a name this code doesn't know is read as written: one through a link
// in the folder isn't followed.
fn places<'a>(input: &'a Value, found: &mut Vec<&'a str>) {
    match input {
        Value::String(text) if text.starts_with(['/', '~']) || text.contains("..") => {
            found.push(text);
        }
        Value::Array(items) => items.iter().for_each(|item| places(item, found)),
        Value::Object(fields) => fields.values().for_each(|field| places(field, found)),
        _ => {}
    }
}

/// A command's request: whether it is given `root` (or a folder in it) to run in, or none, and
/// spells that folder's own path nowhere past a leading `cd` to it. With its paths shortened for
/// Core, `/…/ses_1/git push` would read as `git push`, which it is not.
pub(super) fn runs_inside(tool_call: &Value, root: &str) -> bool {
    let bare = root.trim_end_matches('/');
    let input = &tool_call["rawInput"];
    let spells_it = input["command"].as_str().is_some_and(|command| {
        let cd = format!("cd {bare} && ");
        command.strip_prefix(&cd).unwrap_or(command).contains(bare)
    });
    let root = Path::new(root);
    let cwd = input["cwd"].as_str().unwrap_or_default();
    tool_call["kind"] == "execute" && inside(cwd, root, root) && !spells_it
}

/// The commands a command's request runs, when there are several: each with whether it only
/// reads inside `root`. Empty for a single command, and for one the shell would read more into.
pub(super) fn parts(tool_call: &Value, root: &str) -> Vec<AskPart> {
    let root = Path::new(root);
    let input = &tool_call["rawInput"];
    let cwd = root.join(input["cwd"].as_str().unwrap_or_default());
    let parts = (input["command"].as_str())
        .filter(|_| tool_call["kind"] == "execute")
        .and_then(|command| command::read_parts(command, root, cwd))
        .unwrap_or_default();
    match parts.len() {
        0 | 1 => Vec::new(),
        _ => (parts.into_iter())
            .map(|(command, reads)| AskPart { command, reads })
            .collect(),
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
    ".gitconfig",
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

/// `path`, read from `cwd`, with its `.` and `..` followed by name. `None` for `~`, and for one
/// that climbs past the top.
fn named(path: &str, cwd: &Path) -> Option<PathBuf> {
    if path.starts_with('~') {
        return None;
    }
    let mut named = PathBuf::new();
    for part in cwd.join(path).components() {
        match part {
            Component::CurDir => {}
            Component::ParentDir => {
                if !named.pop() {
                    return None;
                }
            }
            part => named.push(part),
        }
    }
    Some(named)
}

/// Whether `path`, read from `cwd`, stays in `root`: never `~`, no `..` out of it, and, when it
/// exists, no symlink out of it either. A program follows `..` on the disk, through whatever
/// link comes before it (`link/../x` is read where the link leads), so a path that climbs is
/// only inside when it is there to follow.
fn inside(path: &str, root: &Path, cwd: &Path) -> bool {
    let Some(named) = named(path, cwd) else {
        return false;
    };
    let read = cwd.join(path);
    let climbs = read.components().any(|part| part == Component::ParentDir);
    let real_root = std::fs::canonicalize(root).unwrap_or_else(|_| root.to_owned());
    named.starts_with(root)
        && match std::fs::canonicalize(&read) {
            Ok(real) => real.starts_with(&real_root),
            Err(_) => !climbs,
        }
}

/// The folder `path` names, read from `cwd`, when it is in `root` by plain folder names: no
/// symlink on its way, so the shell (which follows a later `..` by name) and a program (which
/// follows it on the disk) mean the same place.
fn folder(path: &str, root: &Path, cwd: &Path) -> Option<PathBuf> {
    let named = named(path, cwd)?;
    let under = named.strip_prefix(root).ok()?;
    let real = std::fs::canonicalize(&named).ok()?;
    (real.is_dir() && real == std::fs::canonicalize(root).ok()?.join(under)).then_some(named)
}

#[cfg(test)]
mod tests;
