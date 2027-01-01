//! Which shell commands only look: every part a read-only program, every path in the session's
//! worktree.

use std::path::{Path, PathBuf};

use super::inside;

/// `git status && ls -la | grep x`: every part a read-only program, every path in `root`.
pub(super) fn only_reads(command: &str, root: &Path, cwd: PathBuf) -> bool {
    read_parts(command, root, cwd).is_some_and(|parts| parts.iter().all(|(_, reads)| *reads))
}

/// The command's parts in order, each with whether it only reads inside `root`. `None` when the
/// shell would do more than run them, or they change folder too often to follow.
pub(super) fn read_parts(command: &str, root: &Path, cwd: PathBuf) -> Option<Vec<(String, bool)>> {
    // ponytail: a short allow-list; anything it doesn't know asks, as before.
    // Dropping errors, or sending them where the output goes, writes nothing.
    let command = command.replace("2>/dev/null", "").replace("2>&1", "");
    let parts = parts(&command)?;
    // Where each part may run: a `cd` might fail, or run in a pipe's subshell, so the folders
    // before it stay possible too.
    let mut cwds = vec![cwd];
    // A `cd` may have left `root`: nothing after it is a look inside, whatever it names.
    let mut left = false;
    let mut read = Vec::new();
    for part in &parts {
        let words: Vec<&str> = part.iter().map(String::as_str).collect();
        let (program, args) = match words.as_slice() {
            [] => continue,
            // `cd -` goes back to where the shell was before: unknown here.
            ["cd", to] if !to.starts_with('-') => {
                left |= !cwds.iter().all(|cwd| inside(to, root, cwd));
                read.push((part.join(" "), !left));
                let moved: Vec<PathBuf> = cwds.iter().map(|cwd| cwd.join(to)).collect();
                cwds.extend(moved);
                cwds.sort();
                cwds.dedup();
                // ponytail: many `cd`s ask instead of tracking every folder they could leave.
                if cwds.len() > 16 {
                    return None;
                }
                continue;
            }
            // `rtk`, an output filter people put in front of every command an agent runs: it
            // runs the program named after it, and `rtk read` is its `cat`. With it in front a
            // review asked before every read (2027-01-01 walk).
            ["rtk", "read", files @ ..] => ("cat", files),
            ["rtk", "proxy", program, args @ ..]
            | ["rtk", program, args @ ..]
            | [program, args @ ..] => (*program, args),
        };
        // `gh` is given numbers, names and API paths, never files: `gh_only_reads` leaves out
        // the flags that read one.
        let reads_inside =
            |cwd: &PathBuf| program == "gh" || args.iter().all(|arg| arg_inside(arg, root, cwd));
        let reads = !left && part_only_reads(program, args) && cwds.iter().all(reads_inside);
        read.push((part.join(" "), reads));
    }
    Some(read)
}

/// The command's parts (what `|`, `;` and `&` separate), each as its words with their quotes
/// taken off. `None` when the shell would do more than run them: redirect, substitute, expand
/// braces or escape, which make it read a path the words don't show (`cat </etc/x`,
/// `cat {/etc/x,y}`, `cat \/etc/x`), or when a quote never closes.
// ponytail: `$`, a backtick and `\` ask inside single quotes too, where they are plain text.
fn parts(command: &str) -> Option<Vec<Vec<String>>> {
    let mut parts = vec![Vec::new()];
    let mut word: Option<String> = None;
    let mut quote = None;
    for letter in command.chars() {
        match (quote, letter) {
            (_, '`' | '$' | '\\' | '\n') => return None,
            (Some(open), _) if letter == open => quote = None,
            (Some(_), _) => word.get_or_insert_default().push(letter),
            (None, '\'' | '"') => {
                quote = Some(letter);
                word.get_or_insert_default();
            }
            (None, '>' | '<' | '{') => return None,
            (None, '|' | ';' | '&') => {
                parts.last_mut()?.extend(word.take());
                parts.push(Vec::new());
            }
            (None, _) if letter.is_whitespace() => parts.last_mut()?.extend(word.take()),
            (None, _) => word.get_or_insert_default().push(letter),
        }
    }
    if quote.is_some() {
        return None;
    }
    parts.last_mut()?.extend(word);
    Some(parts)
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

fn part_only_reads(program: &str, args: &[&str]) -> bool {
    // Flags that make a looking program write a file or run another one.
    let writes = |flags: &[&str]| {
        args.iter()
            .any(|arg| flags.iter().any(|flag| arg.starts_with(flag)))
    };
    match program {
        "pwd" | "ls" | "cat" | "head" | "tail" | "wc" | "grep" | "file" | "stat" | "du"
        | "which" | "echo" | "printf" | "basename" | "dirname" | "realpath" | "true" | "false"
        | "test" | "[" | "diff" | "cut" | "tr" | "nl" | "column" | "jq" => true,
        "rg" => !writes(&["--pre"]),
        "sort" => !writes(&["-o", "--output", "--compress-program"]),
        "tree" => !writes(&["-o"]),
        "find" => !writes(&["-exec", "-ok", "-delete", "-fprint", "-fls"]),
        // A second name is the file it writes.
        "uniq" => args.iter().all(|arg| arg.starts_with('-')),
        "command" => matches!(args, ["-v", _]),
        // Printing lines by number only (`sed -n '10,40p' a.rs`): any other script may write
        // (`w`), run (`e`) or edit in place.
        "sed" => match args {
            ["-n", script, files @ ..] => {
                script.contains('p')
                    && script
                        .chars()
                        .all(|letter| letter.is_ascii_digit() || ",;p".contains(letter))
                    && files.iter().all(|file| !file.starts_with('-'))
            }
            _ => false,
        },
        "git" => git_only_reads(args),
        "gh" => gh_only_reads(args),
        _ => false,
    }
}

/// The flags of `git branch` and `git tag` that only list: a bare name would make one.
const LISTS: &[&str] = &[
    "-a",
    "-r",
    "-l",
    "-v",
    "-vv",
    "--all",
    "--remotes",
    "--list",
    "--verbose",
    "--show-current",
    "--merged",
    "--no-merged",
];
/// What `git fetch` may be told besides a remote's name and its branches.
const FETCHES: &[&str] = &["--all", "--prune", "-p", "--tags", "--quiet", "-q"];

/// `git log`, `git -C repo show`, `git branch -a`: a subcommand that only looks, and `fetch`,
/// which brings the repo's own remote up to date and leaves the files and branches alone.
fn git_only_reads(args: &[&str]) -> bool {
    // Before the subcommand: `--no-pager`, and `-C <folder>`, which is checked as a path like
    // every argument. `-c` sets what git runs, so it asks.
    let mut rest = args;
    let mut moved = false;
    loop {
        rest = match rest {
            ["--no-pager", rest @ ..] => rest,
            ["-C", _, rest @ ..] => {
                moved = true;
                rest
            }
            _ => break,
        };
    }
    let has = |flags: &[&str]| {
        rest.iter()
            .any(|arg| flags.iter().any(|flag| arg.starts_with(flag)))
    };
    let looks = match rest {
        [
            "status" | "log" | "diff" | "show" | "blame" | "grep" | "describe" | "shortlog"
            | "ls-files" | "ls-tree" | "rev-parse" | "rev-list" | "merge-base" | "cat-file"
            | "for-each-ref" | "show-ref" | "name-rev" | "diff-tree",
            ..,
        ]
        | ["stash" | "worktree", "list", ..]
        | ["stash" | "reflog", "show", ..]
        | ["reflog"]
        | ["remote"]
        | ["remote", "-v"]
        | ["remote", "get-url", _] => true,
        ["branch" | "tag", flags @ ..] => flags.iter().all(|flag| LISTS.contains(flag)),
        // A `:` would write a branch here (`main:main`) or name another server.
        ["fetch", what @ ..] => what.iter().all(|arg| match arg.strip_prefix('-') {
            Some(_) => FETCHES.contains(arg),
            None => !arg.contains(':'),
        }),
        _ => false,
    };
    // `-O` opens the files a `git grep` finds in a program. The last two read a file by a path
    // that `-C` moved, so it isn't where the check above looked.
    looks
        && !has(&[
            "--output",
            "--ext-diff",
            "-o",
            "-O",
            "--open-files-in-pager",
        ])
        && !(moved && has(&["--no-index", "--contents"]))
}

/// `gh pr view 12`, `gh run view 99 --log`, a GET on the API: GitHub is asked, nothing is sent
/// to it, and no browser opens.
fn gh_only_reads(args: &[&str]) -> bool {
    let has = |flags: &[&str]| {
        args.iter()
            .any(|arg| flags.iter().any(|flag| arg.starts_with(flag)))
    };
    match args {
        [
            "pr" | "issue",
            "view" | "diff" | "checks" | "list" | "status",
            ..,
        ]
        | ["run" | "workflow" | "release", "view" | "list", ..]
        | ["repo", "view", ..] => !args.iter().any(|arg| *arg == "-w" || *arg == "--web"),
        // A method, a field or a body makes it more than a GET; `graphql` needs one.
        ["api", ..] => !has(&[
            "-X",
            "--method",
            "-f",
            "-F",
            "--field",
            "--raw-field",
            "--input",
        ]),
        _ => false,
    }
}
