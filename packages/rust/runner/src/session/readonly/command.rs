//! Which shell commands only look: every part a read-only program, every path in the session's
//! worktree.

use std::path::{Path, PathBuf};

use super::{folder, inside};

/// `git status && ls -la | grep x`: every part a read-only program, every path in `root`.
pub(super) fn only_reads(command: &str, root: &Path, cwd: PathBuf) -> bool {
    read_parts(command, root, cwd).is_some_and(|parts| parts.iter().all(|(_, reads)| *reads))
}

/// The command's parts in order, each with whether it only reads inside `root`. `None` when the
/// shell would do more than run them, or they change folder too often to follow.
pub(super) fn read_parts(command: &str, root: &Path, cwd: PathBuf) -> Option<Vec<(String, bool)>> {
    // ponytail: a short allow-list; anything it doesn't know asks, as before.
    let parts = parts(command)?;
    // Where each part may run: a `cd` might fail, or run in a pipe's subshell, so the folders
    // before it stay possible too. Each is a plain folder ([`folder`]).
    // ponytail: the check starts from the folder the command is given. An agent's shell that a
    // command before left somewhere else in `root` reads a relative path from there.
    let mut cwds = vec![folder(".", root, &cwd)?];
    // A `cd` may have left `root`: nothing after it is a look inside, whatever it names.
    let mut left = false;
    let mut read = Vec::new();
    for part in &parts {
        let words: Vec<&str> = part.iter().map(String::as_str).collect();
        let (program, args) = match words.as_slice() {
            [] => continue,
            // `cd -` goes back to where the shell was before, and zsh can read `cd +1` the same
            // way: unknown here.
            ["cd", to] if !to.starts_with(['-', '+']) => {
                let moved: Vec<PathBuf> =
                    (cwds.iter().filter_map(|cwd| folder(to, root, cwd))).collect();
                left |= moved.len() != cwds.len();
                read.push((part.join(" "), !left));
                cwds.extend(moved);
                cwds.sort();
                cwds.dedup();
                // ponytail: many `cd`s ask instead of tracking every folder they could leave.
                if cwds.len() > 16 {
                    return None;
                }
                continue;
            }
            // `rtk`, an output filter people put in front of every command an agent runs. With
            // it in front a review asked before every read (2027-01-01 walk). `rtk read` is its
            // `cat`, and its `grep` hands its flags to `rg`.
            ["rtk", "read", files @ ..] => ("cat", files),
            ["rtk", "grep", args @ ..] => ("rg", args),
            ["rtk", "proxy", program, args @ ..] => (*program, args),
            ["rtk", program, args @ ..] if RTK_RUNS.contains(program) => (*program, args),
            [program, args @ ..] => (*program, args),
        };
        // `gh` is given numbers, names and API paths, never files: `gh_only_reads` leaves out
        // the flags that read one.
        let reads_inside =
            |cwd: &PathBuf| program == "gh" || args.iter().all(|arg| arg_inside(arg, root, cwd));
        // Git reads its paths from where its `-C`s lead.
        let in_a_checkout = |cwd: &PathBuf| {
            program != "git"
                || checkout(args, root, cwd)
                    .is_some_and(|(at, paths)| paths.iter().all(|arg| arg_inside(arg, root, &at)))
        };
        let reads = !left
            && part_only_reads(program, args)
            && cwds
                .iter()
                .all(|cwd| reads_inside(cwd) && in_a_checkout(cwd));
        read.push((part.join(" "), reads));
    }
    Some(read)
}

/// The `rtk` subcommands that run the program of the same name with the words after them. Its
/// others run something of their own: `rtk test <command>` runs that command.
const RTK_RUNS: &[&str] = &["git", "gh", "ls", "tree", "find", "rg", "wc"];
/// Where errors may go without anything being written: dropped, or where the output goes.
const QUIET: &[&str] = &["&1", "/dev/null"];

/// The command's parts (what `|`, `;` and `&` separate), each as its words with their quotes
/// taken off. `None` when the shell would do more than run them: redirect, substitute, expand
/// braces or a pattern, run what brackets hold or escape, which make it read a path or run a
/// program the words don't show (`cat </etc/x`, `cat {/etc/x,y}`, `cat =(id)`, `cat \/etc/x`,
/// `rg x --pr*`), when a quote never closes, or when it holds a blank that parts words for a
/// program and not for the shell.
// ponytail: `$`, a backtick and `\` ask inside single quotes too, where they are plain text.
fn parts(command: &str) -> Option<Vec<Vec<String>>> {
    let mut parts = vec![Vec::new()];
    let mut word: Option<String> = None;
    let mut quote = None;
    // Where the letters already read as a quiet redirect end.
    let mut read_to = 0;
    for (at, letter) in command.char_indices() {
        if at < read_to {
            continue;
        }
        match (quote, letter) {
            (_, '`' | '$' | '\\') => return None,
            // Only a space or a tab parts words for the shell. Any other blank sits inside a
            // word there and would part two here: `sed -n '1p;'\rw\r.git/config x` writes a file.
            (_, _)
                if !matches!(letter, ' ' | '\t')
                    && (letter.is_whitespace() || letter.is_control()) =>
            {
                return None;
            }
            (Some(open), _) if letter == open => quote = None,
            (Some(_), _) => word.get_or_insert_default().push(letter),
            (None, '\'' | '"') => {
                quote = Some(letter);
                word.get_or_insert_default();
            }
            // `2>&1` and `2>/dev/null` write nothing, as words of their own: `x2>&1y` names a
            // file.
            (None, '>') if word.as_deref() == Some("2") => {
                let rest = &command[at + 1..];
                let after = QUIET.iter().find_map(|to| rest.strip_prefix(to))?;
                let ends = |next: char| next.is_whitespace() || "|;&".contains(next);
                if !after.is_empty() && !after.starts_with(ends) {
                    return None;
                }
                word = None;
                read_to = command.len() - after.len();
            }
            // A pattern becomes the names that match it, which nobody checked: `--pr*` a file
            // named `--pre=sh`, `.?` the folder above, and `^x` or `x#` where zsh is set to read
            // them as one. And zsh reads `=ls` as that program's path.
            (None, '>' | '<' | '{' | '(' | ')' | '*' | '?' | '[' | '^' | '#') => return None,
            (None, '=') if word.is_none() => return None,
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

/// Whether an argument is one of these flags, however the program lets it be written: a short
/// one joined to others (`-uo`), a long one cut short (`--outp`) or with its value
/// (`--output=x`). `long` goes without its dashes.
// ponytail: a short flag's letter anywhere in a joined word counts, so a value that holds it
// (`-Sfoo`) asks too.
fn has_flag(args: &[&str], short: &str, long: &[&str]) -> bool {
    args.iter().any(|arg| match arg.strip_prefix("--") {
        Some(name) => {
            let name = name.split('=').next().unwrap_or(name);
            let same = |flag: &&str| flag.starts_with(name) || name.starts_with(*flag);
            !name.is_empty() && long.iter().any(same)
        }
        None => arg.starts_with('-') && arg.contains(|letter| short.contains(letter)),
    })
}

/// A filter that reads the environment would print the tokens an agent and `gh` run with.
// ponytail: any word that holds "env" asks, a field named `environment` too.
fn reads_environment(args: &[&str]) -> bool {
    args.iter().any(|arg| arg.contains("env"))
}

/// What `find` may be told: tests that only look, and printing. Whatever else it knows deletes,
/// runs a program or writes a file, under names that change with the `find` installed (`-delete`,
/// `-rm`, `-exec`, `-fprint`), or follows links out of the folder.
const FINDS: &[&str] = &[
    "-name",
    "-iname",
    "-path",
    "-ipath",
    "-type",
    "-maxdepth",
    "-mindepth",
    "-newer",
    "-mtime",
    "-mmin",
    "-size",
    "-empty",
    "-prune",
    "-regex",
    "-iregex",
    "-not",
    "-a",
    "-and",
    "-o",
    "-or",
    "-print",
    "-print0",
    "-xdev",
];

fn part_only_reads(program: &str, args: &[&str]) -> bool {
    match program {
        // Not `printf`: `-v`, `%n` and zsh's `%d` set a variable of the shell's own, its
        // `PATH` or its `HOME`.
        "pwd" | "cat" | "head" | "tail" | "stat" | "which" | "echo" | "basename" | "dirname"
        | "realpath" | "true" | "false" | "test" | "cut" | "tr" | "nl" | "column" => true,
        // `-C` writes a file, and names read from a list (`-f`, `--files0-from`) aren't checked
        // here: a pipe can hand it any path on the machine.
        "file" => !has_flag(args, "Cf", &["compile", "files-from"]),
        "wc" => !has_flag(args, "", &["files0-from"]),
        // Links followed out of the folder, by what goes through folders. `diff` does it for
        // two folders with no flag at all, so it asks.
        "ls" => !has_flag(args, "L", &["dereference"]),
        "du" => !has_flag(args, "L", &["files0-from", "dereference"]),
        "grep" => !has_flag(args, "RS", &["dereference-recursive"]),
        // A filter kept in a file isn't read here, and a module may hold what is refused here.
        "jq" => {
            !reads_environment(args)
                && !has_flag(args, "fL", &["from-file", "library-path"])
                && !(args.iter()).any(|arg| arg.contains("include") || arg.contains("import"))
        }
        // Flags that make a looking program write a file, run another one or follow links out.
        "rg" => !has_flag(args, "L", &["pre", "hostname-bin", "follow"]),
        "sort" => !has_flag(args, "o", &["output", "compress-program", "files0-from"]),
        // `-R` runs it again in every folder with `-o`, `-l` follows links.
        "tree" => !has_flag(args, "oRl", &[]),
        "find" => args.iter().all(|arg| {
            let number = |arg: &str| arg[1..].bytes().all(|digit| digit.is_ascii_digit());
            !arg.starts_with('-') || FINDS.contains(arg) || number(arg)
        }),
        // A second name is the file it writes: after `-` (its input) or `--` a name may start
        // with a dash.
        "uniq" => (args.iter()).all(|arg| arg.starts_with('-') && !matches!(*arg, "-" | "--")),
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
        && !has_flag(rest, "O", &["output", "ext-diff", "open-files-in-pager"])
        && !rest.iter().any(|arg| arg.starts_with("-o"))
        && !(moved && has_flag(rest, "", &["no-index", "contents"]))
}

/// Where `git`, started in `cwd`, is moved to by its `-C`s, with the words after them, when it
/// finds the checkout that folder is in: on its way up to `root` it meets a `.git` before any
/// folder laid out like a repo of its own (one that holds a `HEAD`), whose settings may name a
/// program for git to run.
fn checkout<'a>(args: &'a [&'a str], root: &Path, cwd: &Path) -> Option<(PathBuf, &'a [&'a str])> {
    let mut at = cwd.to_owned();
    let mut rest = args;
    loop {
        rest = match rest {
            ["--no-pager", rest @ ..] => rest,
            ["-C", to, rest @ ..] => {
                at = folder(to, root, &at)?;
                rest
            }
            _ => break,
        };
    }
    let found = (at.ancestors().take_while(|at| at.starts_with(root))).find_map(|at| {
        let head = at.join("HEAD").symlink_metadata();
        if head.is_ok_and(|head| !head.is_dir()) {
            Some(false)
        } else {
            at.join(".git").exists().then_some(true)
        }
    });
    found.unwrap_or(false).then_some((at, rest))
}

/// What a GET on the API may carry besides its path. Any other flag may make it more than a
/// GET: a method, a field, a body, another host.
const API_FLAGS: &[&str] = &[
    "--paginate",
    "--slurp",
    "--include",
    "-i",
    "--silent",
    "--jq",
    "-q",
    "--template",
    "-t",
    "--cache",
];

/// `gh pr view 12`, `gh run view 99 --log`, a GET on the API: GitHub is asked, nothing is sent
/// to it, no browser opens, and its own token isn't printed.
fn gh_only_reads(args: &[&str]) -> bool {
    if reads_environment(args) {
        return false;
    }
    match args {
        [
            "pr" | "issue",
            "view" | "diff" | "checks" | "list" | "status",
            ..,
        ]
        | ["run" | "workflow" | "release", "view" | "list", ..]
        | ["repo", "view", ..] => {
            // A full address, or a repo named with its server (`host/owner/repo`,
            // `git@host:owner/repo`), asks another server than GitHub.
            let elsewhere = |arg: &&str| {
                let names_a_server =
                    (arg.split_once('/')).is_some_and(|(owner, _)| owner.contains([':', '@']));
                arg.contains("://") || arg.matches('/').count() > 1 || names_a_server
            };
            !has_flag(args, "w", &["web"]) && !args.iter().any(elsewhere)
        }
        ["api", rest @ ..] => {
            let mut rest = rest.iter();
            while let Some(arg) = rest.next() {
                let reads = match arg.split_once('=') {
                    // A full address may name another server.
                    _ if !arg.starts_with('-') => !arg.contains("://"),
                    Some(("--header", value)) => asks_a_format(value),
                    Some((flag, _)) => flag.starts_with("--") && API_FLAGS.contains(&flag),
                    None if matches!(*arg, "-H" | "--header") => {
                        rest.next().is_some_and(|value| asks_a_format(value))
                    }
                    None => API_FLAGS.contains(arg),
                };
                if !reads {
                    return false;
                }
            }
            true
        }
        _ => false,
    }
}

/// A header that only says how the answer should be written: `Accept: application/vnd.github.diff`.
fn asks_a_format(header: &str) -> bool {
    let header = header.to_ascii_lowercase();
    header.starts_with("accept:") || header.starts_with("x-github-api-version:")
}
