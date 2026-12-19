//! What Core reads out of a note's Markdown on every save: its wikilinks, words, checklist and
//! preview. A line scanner for the small subset Lore draws, not a Markdown parser: fenced code
//! (```` ``` ```` or `~~~`) and inline code spans are skipped.

use std::ops::Range;

/// One `[[Title]]` or `[[Title|alias]]`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Link<'a> {
    /// The title it opens, trimmed.
    pub title: &'a str,
    /// The text shown instead, when given.
    pub alias: Option<&'a str>,
    /// The line it is on, from 0.
    pub line: usize,
    /// That line's text.
    pub text: &'a str,
    /// The `[[…]]`, in bytes of `text`.
    pub range: Range<usize>,
}

/// A note's checklist.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Tasks {
    /// `- [x]` lines.
    pub done: u32,
    /// All `- [ ]` and `- [x]` lines.
    pub total: u32,
}

/// The lines outside fenced code, with their numbers.
fn prose(body: &str) -> impl Iterator<Item = (usize, &str)> {
    let mut fenced = false;
    body.lines().enumerate().filter(move |(_, line)| {
        let t = line.trim_start();
        if t.starts_with("```") || t.starts_with("~~~") {
            fenced = !fenced;
            return false;
        }
        !fenced
    })
}

/// The byte ranges of a line's inline code spans (`` `x` ``), unclosed ones left out.
fn code_spans(line: &str) -> Vec<Range<usize>> {
    let ticks: Vec<usize> = line.match_indices('`').map(|(i, _)| i).collect();
    ticks
        .as_chunks::<2>()
        .0
        .iter()
        .map(|[a, b]| *a..*b + 1)
        .collect()
}

/// Every wikilink outside code, in order.
#[must_use]
pub fn links(body: &str) -> Vec<Link<'_>> {
    let mut found = Vec::new();
    for (n, line) in prose(body) {
        let code = code_spans(line);
        let mut from = 0;
        while let Some(open) = line[from..].find("[[").map(|i| i + from) {
            let Some(close) = line[open + 2..].find("]]").map(|i| i + open + 2) else {
                break;
            };
            from = close + 2;
            if code.iter().any(|c| c.contains(&open)) {
                continue;
            }
            let inner = &line[open + 2..close];
            if inner.contains('[') {
                // `[[a [[b]]`: the link is the innermost one.
                from = open + 2;
                continue;
            }
            let (title, alias) = match inner.split_once('|') {
                Some((t, a)) => (t.trim(), Some(a.trim()).filter(|a| !a.is_empty())),
                None => (inner.trim(), None),
            };
            if !title.is_empty() {
                found.push(Link {
                    title,
                    alias,
                    line: n,
                    text: line,
                    range: open..close + 2,
                });
            }
        }
    }
    found
}

/// A line without its block marker (`## `, `- [ ] `, `- `, `> `, `1. `).
fn unmarked(line: &str) -> &str {
    let t = line.trim_start();
    let t = t.trim_start_matches('#');
    let t = t.strip_prefix(' ').unwrap_or(t);
    for marker in [
        "- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "* [x] ", "- ", "* ", "> ",
    ] {
        if let Some(rest) = t.strip_prefix(marker) {
            return rest;
        }
    }
    match t.split_once(". ") {
        Some((n, rest)) if !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()) => rest,
        _ => t,
    }
}

/// Words outside fence lines: runs of non-space holding a letter or digit.
#[must_use]
pub fn word_count(body: &str) -> u32 {
    let mut fenced = false;
    let mut words = 0u32;
    for line in body.lines() {
        let t = line.trim_start();
        if t.starts_with("```") || t.starts_with("~~~") {
            fenced = !fenced;
            continue;
        }
        let line = if fenced { line } else { unmarked(line) };
        let n = (line.split_whitespace()).filter(|w| w.chars().any(char::is_alphanumeric));
        words = words.saturating_add(u32::try_from(n.count()).unwrap_or(u32::MAX));
    }
    words
}

/// The checklist: `- [ ]` / `- [x]` lines outside code.
#[must_use]
pub fn tasks(body: &str) -> Tasks {
    let mut tasks = Tasks::default();
    for (_, line) in prose(body) {
        let t = line.trim_start();
        let Some(rest) = t.strip_prefix("- [").or_else(|| t.strip_prefix("* [")) else {
            continue;
        };
        match rest.get(..2) {
            Some("x]" | "X]") => {
                tasks.done += 1;
                tasks.total += 1;
            }
            Some(" ]") => tasks.total += 1,
            _ => {}
        }
    }
    tasks
}

/// A line as plain text: no block marker, `**`, backticks or link brackets (an alias shows).
#[must_use]
pub fn plain(line: &str) -> String {
    let mut out = String::with_capacity(line.len());
    let mut rest = unmarked(line);
    while let Some(open) = rest.find("[[") {
        out.push_str(&rest[..open]);
        let after = &rest[open + 2..];
        let Some(close) = after.find("]]") else {
            rest = after;
            break;
        };
        let inner = &after[..close];
        out.push_str(
            inner
                .split_once('|')
                .map_or(inner, |(_, alias)| alias)
                .trim(),
        );
        rest = &after[close + 2..];
    }
    out.push_str(rest);
    out.replace("**", "").replace('`', "").trim().to_owned()
}

/// Up to `max` characters of text after the headings: the first lines a card shows.
#[must_use]
pub fn preview(body: &str, max: usize) -> String {
    let mut out = String::new();
    for (_, line) in prose(body) {
        let t = line.trim_start();
        let skip = t.starts_with('#')
            || t.starts_with('|')
            || t.starts_with("![")
            || t.trim_end() == "---"
            || t.is_empty();
        if skip {
            continue;
        }
        let text = plain(line);
        if text.is_empty() {
            continue;
        }
        if !out.is_empty() {
            out.push(' ');
        }
        out.push_str(&text);
        if out.chars().count() > max {
            break;
        }
    }
    if out.chars().count() > max {
        let cut: String = out.chars().take(max.saturating_sub(1)).collect();
        return format!("{}…", cut.trim_end());
    }
    out
}

/// The length of `s` in UTF-16 code units: offsets for NSRange and JavaScript.
#[must_use]
pub fn utf16_len(s: &str) -> u32 {
    u32::try_from(s.encode_utf16().count()).unwrap_or(u32::MAX)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn links_skip_code_and_take_aliases() {
        let body = "See [[Harbor deploy]] and [[Rollback runbook|the runbook]].\n\
                    `[[not a link]]` but [[ Soup ]]\n```\n[[fenced]]\n```\n[[]] [[a [[Inner]] [[open";
        let found: Vec<_> = links(body)
            .iter()
            .map(|l| (l.title, l.alias, l.line))
            .collect();
        assert_eq!(
            found,
            vec![
                ("Harbor deploy", None, 0),
                ("Rollback runbook", Some("the runbook"), 0),
                ("Soup", None, 1),
                ("Inner", None, 5),
            ]
        );
        let first = &links(body)[0];
        assert_eq!(&first.text[first.range.clone()], "[[Harbor deploy]]");
    }

    #[test]
    fn counts_words_and_tasks() {
        let body = "# Plan\n- [x] Finish the [[Release 2.4 checklist]]\n- [ ] Buy lentils\n\
                    ```sh\nharbor deploy\n```\n* [ ] three";
        assert_eq!(word_count(body), 1 + 5 + 2 + 2 + 1);
        assert_eq!(tasks(body), Tasks { done: 1, total: 3 });
        assert_eq!(word_count(""), 0);
    }

    #[test]
    fn previews_read_as_text() {
        let body = "# Saturday 19 December\n## Plan\n- [x] Finish the [[Release 2.4 checklist|release list]]\n\
                    - [ ] Buy **lentils** for `soup`\n";
        assert_eq!(
            preview(body, 300),
            "Finish the release list Buy lentils for soup"
        );
        assert_eq!(preview(body, 10), "Finish th…");
        assert_eq!(preview("# Only a title", 300), "");
        assert_eq!(utf16_len("a😀"), 3);
    }
}
