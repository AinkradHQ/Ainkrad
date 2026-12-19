//! The 3-way line merge of a save from a stale base: `base` is the text the client edited from,
//! `head` what Core holds now, `yours` what the client sent. Changes to different lines merge;
//! changes to the same lines (or two insertions at one place) are regions to pick from. The line
//! diff is `diffy`'s (Myers); the merge over it is ours, so the regions can be handed back.

use diffy::{DiffOptions, Line};

/// What a merge came to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Merge {
    /// Every change kept.
    Clean {
        /// The merged text.
        text: String,
        /// How many lines `head`'s changes brought in (lines added, or removed when it only removed).
        head_lines: u32,
        /// The line of `text` (from 0) where the first of `head`'s changes landed.
        head_at: Option<usize>,
    },
    /// Both sides changed the same lines; nothing was merged.
    Overlap(Vec<Region>),
}

/// Lines both sides changed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Region {
    /// Where it starts in `head`, from 1.
    pub line: usize,
    /// The lines in `base`.
    pub base: String,
    /// Those lines in `head`.
    pub head: String,
    /// Those lines in `yours`.
    pub yours: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Side {
    Head,
    Yours,
}

/// `base[start..end]` becomes `lines`.
struct Change<'a> {
    side: Side,
    start: usize,
    end: usize,
    lines: Vec<&'a str>,
}

/// The changes from `base` to `other`, by base line (lines keep their `\n`).
fn changes<'a>(base: &str, other: &'a str, side: Side) -> Vec<Change<'a>> {
    let theirs: Vec<&'a str> = other.split_inclusive('\n').collect();
    // diffy numbers a non-empty range from 1, an empty one by the line before it.
    let from = |r: diffy::HunkRange| {
        if r.is_empty() {
            r.start()
        } else {
            r.start() - 1
        }
    };
    let patch = DiffOptions::new()
        .set_context_len(0)
        .create_patch(base, other);
    patch
        .hunks()
        .iter()
        .map(|hunk| {
            let (old, new) = (hunk.old_range(), hunk.new_range());
            let (start, at) = (from(old), from(new));
            Change {
                side,
                start,
                end: start + old.len(),
                lines: theirs[at..at + new.len()].to_vec(),
            }
        })
        .collect()
}

/// `base[start..end]` with `changes` (all inside it) applied.
fn applied<'a>(
    base: &[&'a str],
    start: usize,
    end: usize,
    changes: &[&Change<'a>],
) -> Vec<&'a str> {
    let mut out = Vec::new();
    let mut at = start;
    for c in changes {
        out.extend_from_slice(&base[at..c.start]);
        out.extend_from_slice(&c.lines);
        at = c.end;
    }
    out.extend_from_slice(&base[at..end]);
    out
}

/// Merges `base → head` and `base → yours`. Lines are compared without their final `\n`, so a
/// text whose last line has none merges like one that has it; the merge then ends in a newline
/// when the side that changed that ending says so (`yours` when both did).
#[must_use]
pub fn merge(base: &str, head: &str, yours: &str) -> Merge {
    if yours == base || head == yours {
        return clean(head, 0, None);
    }
    if head == base {
        return clean(yours, 0, None);
    }
    let ends = |s: &str| s.is_empty() || s.ends_with('\n');
    let full = |s: &str| {
        if ends(s) {
            s.to_owned()
        } else {
            format!("{s}\n")
        }
    };
    let newline = if ends(yours) == ends(base) {
        ends(head)
    } else {
        ends(yours)
    };
    match merge_lines(&full(base), &full(head), &full(yours)) {
        Merge::Clean {
            mut text,
            head_lines,
            head_at,
        } => {
            if !newline && text.ends_with('\n') {
                text.pop();
            }
            clean(&text, head_lines, head_at)
        }
        overlap => overlap,
    }
}

/// The merge of three texts that each end in `\n` (or are empty).
fn merge_lines(base: &str, head: &str, yours: &str) -> Merge {
    let lines: Vec<&str> = base.split_inclusive('\n').collect();
    let mut all = changes(base, head, Side::Head);
    all.extend(changes(base, yours, Side::Yours));
    all.sort_by_key(|c| (c.start, c.end, c.side == Side::Yours));

    let (mut out, mut regions) = (Vec::<&str>::new(), Vec::new());
    let (mut at, mut head_shift, mut head_lines, mut head_at) = (0usize, 0isize, 0u32, None);
    let mut i = 0;
    while i < all.len() {
        let (start, mut end) = (all[i].start, all[i].end);
        let mut j = i + 1;
        while j < all.len() && (all[j].start < end || all[j].start == start) {
            end = end.max(all[j].end);
            j += 1;
        }
        let cluster: Vec<&Change> = all[i..j].iter().collect();
        i = j;
        out.extend_from_slice(&lines[at..start]);
        at = end;
        let (heads, yours_): (Vec<&Change>, Vec<&Change>) =
            cluster.iter().partition(|c| c.side == Side::Head);
        let head_text = applied(&lines, start, end, &heads);
        let head_line = start.saturating_add_signed(head_shift);
        head_shift += head_text.len() as isize - (end - start) as isize;
        if yours_.is_empty() {
            head_at.get_or_insert(out.len());
            head_lines += heads
                .iter()
                .map(|c| c.lines.len().max(c.end - c.start) as u32)
                .sum::<u32>();
            out.extend(head_text);
        } else {
            let yours_text = applied(&lines, start, end, &yours_);
            if heads.is_empty() || head_text == yours_text {
                out.extend(yours_text);
            } else {
                regions.push(Region {
                    line: head_line + 1,
                    base: lines[start..end].concat(),
                    head: head_text.concat(),
                    yours: yours_text.concat(),
                });
            }
        }
    }
    if !regions.is_empty() {
        return Merge::Overlap(regions);
    }
    out.extend_from_slice(&lines[at..]);
    clean(&out.concat(), head_lines, head_at)
}

fn clean(text: &str, head_lines: u32, head_at: Option<usize>) -> Merge {
    Merge::Clean {
        text: text.to_owned(),
        head_lines,
        head_at,
    }
}

/// Words added and removed from `old` to `new`, word by word.
#[must_use]
pub fn words_changed(old: &str, new: &str) -> (u32, u32) {
    let words = |s: &str| {
        s.split_whitespace()
            .map(|w| format!("{w}\n"))
            .collect::<String>()
    };
    let (old, new) = (words(old), words(new));
    let patch = diffy::create_patch(&old, &new);
    let (mut added, mut removed) = (0u32, 0u32);
    for line in patch.hunks().iter().flat_map(|h| h.lines()) {
        match line {
            Line::Insert(_) => added += 1,
            Line::Delete(_) => removed += 1,
            Line::Context(_) => {}
        }
    }
    (added, removed)
}

#[cfg(test)]
mod tests;
