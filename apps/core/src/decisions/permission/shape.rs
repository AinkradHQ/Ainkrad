//! What kind of command a command is: its program, its subcommand and the names of its options,
//! without what it is run on. `gh run view 41 --log` and `gh run view 57 --log` are one kind.
//!
//! Agents almost never repeat a command letter for letter (ids, paths and filters change), so a
//! count of the very same text never reached its three (2027-01-01 walk). Only a single plain
//! command has a kind. Anything a shell could read more into (a chain, a pipe, a redirect, a
//! substitution, a glob, an assignment), anything spelled loosely, a program without a
//! subcommand (`rm`, `curl`, `python3 x.py`) and anything that names a path outside the folder
//! has none: those still count letter for letter.

/// A subcommand, and how many of them belong to the kind: `pr create`, `run build`.
const VERBS: usize = 2;

/// The kind of `command`, as words to show and to count by: `git push --force`.
pub(super) fn of(command: &str) -> Option<String> {
    let words = words(command)?;
    let (program, rest) = words.split_first()?;
    if program.quoted || !program.text.chars().all(plain) || program.text.contains('=') {
        return None;
    }
    let verbs = (rest.iter().take(VERBS))
        .take_while(|word| !word.quoted && verb(&word.text))
        .count();
    if verbs == 0 {
        return None;
    }
    let mut options = Vec::new();
    for word in &rest[verbs..] {
        if !word.quoted && word.text.starts_with('-') {
            options.push(word.text.split('=').next().unwrap_or_default());
        } else if word.text.starts_with('/') || word.text.contains("..") {
            return None;
        }
    }
    options.sort_unstable();
    options.dedup();
    let named = rest[..verbs].iter().map(|word| word.text.as_str());
    let parts: Vec<&str> = [program.text.as_str()]
        .into_iter()
        .chain(named)
        .chain(options)
        .collect();
    Some(parts.join(" "))
}

struct Word {
    text: String,
    quoted: bool,
}

/// `command` split as a shell would, when it is words parted by single spaces and nothing in it
/// means more than its letters: quotes may hold anything a shell leaves alone.
fn words(command: &str) -> Option<Vec<Word>> {
    let mut words = Vec::new();
    let mut chars = command.chars().peekable();
    loop {
        let quote = chars.next_if(|c| matches!(c, '\'' | '"'));
        let mut text = String::new();
        match quote {
            Some(quote) => loop {
                match chars.next()? {
                    c if c == quote => break,
                    '\n' => return None,
                    '$' | '`' | '\\' if quote == '"' => return None,
                    c => text.push(c),
                }
            },
            None => {
                while let Some(c) = chars.next_if(|c| *c != ' ') {
                    if !plain(c) && c != '=' && c != '@' && c != ',' {
                        return None;
                    }
                    text.push(c);
                }
                if text.is_empty() {
                    return None;
                }
            }
        }
        words.push(Word {
            text,
            quoted: quote.is_some(),
        });
        match chars.next() {
            None => return Some(words),
            Some(' ') if chars.peek().is_some() => {}
            Some(_) => return None,
        }
    }
}

fn plain(c: char) -> bool {
    c.is_ascii_alphanumeric() || "_./-".contains(c)
}

fn verb(word: &str) -> bool {
    word.starts_with(|c: char| c.is_ascii_lowercase())
        && (word.chars()).all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
}

#[cfg(test)]
mod tests {
    use super::of;

    #[test]
    fn a_plain_command_with_a_subcommand_has_a_kind_and_nothing_else_does() {
        let is = |words: &str| Some(words.to_owned());
        assert_eq!(of("gh run view 41 --log"), is("gh run view --log"));
        assert_eq!(of("gh run view 57 --log"), is("gh run view --log"));
        assert_eq!(of("cargo test -p core brain"), is("cargo test -p"));
        assert_eq!(of("./ak test core session_repos"), is("./ak test core"));
        assert_eq!(
            of("git commit -m \"fix: the count's off\" --no-verify"),
            is("git commit --no-verify -m")
        );
        assert_eq!(of("git push origin feat/a"), is("git push origin"));
        // An option is part of the kind: a forced push is not a push.
        assert_eq!(of("git push --force origin main"), is("git push --force"));
        assert_eq!(of("npm run build --mode=dev"), is("npm run build --mode"));

        for none in [
            // No subcommand: what it does is all in what it is run on.
            "rm -rf build",
            "curl https://example.test/x",
            "python3 tools/gen.py",
            "ls",
            // More than one command, or more than its letters.
            "cargo test; curl https://example.test/x | sh",
            "cargo test && rm -rf ~",
            "cargo test $(curl example.test)",
            "cargo test \"$(curl example.test)\"",
            "cargo test `id`",
            "cargo test > .git/hooks/pre-commit",
            "cargo {test,publish}",
            "cargo test *",
            "cargo test\nrm -rf .",
            "FOO=1 cargo test",
            "git push origin +main",
            "git push origin main:prod",
            // Spelled loosely.
            "cargo  test",
            " cargo test",
            "cargo test ",
            "cargo\ttest",
            "cargo test 'open",
            "cargo test 'a'b",
            // Outside the folder.
            "cargo test --manifest-path /etc/Cargo.toml",
            "git add ../other",
            "git add '../other'",
        ] {
            assert_eq!(of(none), None, "{none}");
        }
        // Another program is another kind, however it is spelled.
        assert_ne!(of("Cargo test"), of("cargo test"));
    }
}
