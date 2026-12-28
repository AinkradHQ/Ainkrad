//! The 3-way line merge of a save from a stale base: `base` is the text the client edited from,
//! `head` what Core holds now, `yours` what the client sent. Changes to different lines merge;
//! changes to the same lines (or two insertions at one place) are regions to pick from. The line
//! diff is `diffy`'s (Myers); the merge over it is ours, so the regions can be handed back.
//!
//! Notes are private text: `Merge` and `Region` print only sizes in `Debug`, and nothing here
//! should be logged with its contents.

use std::collections::HashMap;
use std::fmt;

use diffy::DiffOptions;

/// The most line edits (lines inserted plus lines deleted) either side may be from the base.
/// Myers' diff costs O((N + M) · D), so past this the merge hands back the whole note as one
/// region instead of spending seconds of CPU under the note's lock.
pub const EDIT_BUDGET: usize = 2000;

/// What a merge came to.
#[derive(Clone, PartialEq, Eq)]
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
    /// Both sides changed the same lines (or too much to tell); nothing was merged.
    Overlap(Vec<Region>),
}

impl fmt::Debug for Merge {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Clean {
                text,
                head_lines,
                head_at,
            } => write!(
                f,
                "Clean {{ text: <{} bytes>, head_lines: {head_lines}, head_at: {head_at:?} }}",
                text.len()
            ),
            Self::Overlap(regions) => f.debug_tuple("Overlap").field(regions).finish(),
        }
    }
}

/// Lines both sides changed.
#[derive(Clone, PartialEq, Eq)]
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

impl fmt::Debug for Region {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "Region {{ line: {}, base: <{} bytes>, head: <{} bytes>, yours: <{} bytes> }}",
            self.line,
            self.base.len(),
            self.head.len(),
            self.yours.len()
        )
    }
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
        Merge::Overlap(mut regions) => {
            // Only the last region can reach the end: give it back each text's own ending.
            if let Some(last) = regions.last_mut() {
                for (text, source) in [
                    (&mut last.base, base),
                    (&mut last.head, head),
                    (&mut last.yours, yours),
                ] {
                    if !ends(source)
                        && text.ends_with('\n')
                        && full(source).ends_with(text.as_str())
                    {
                        text.pop();
                    }
                }
            }
            Merge::Overlap(regions)
        }
    }
}

/// Whether `a` becomes `b` in at most `budget` line edits: Myers' greedy forward pass over what
/// is left without the common start and end, in O((N + M) · budget) time and O(budget) memory.
/// A move off the grid only ever grows past `n` or `m`, so it never lands on `(n, m)`.
fn within(a: &[&str], b: &[&str], budget: usize) -> bool {
    let start = a.iter().zip(b).take_while(|(x, y)| x == y).count();
    let (a, b) = (&a[start..], &b[start..]);
    let end = (a.iter().rev().zip(b.iter().rev()))
        .take_while(|(x, y)| x == y)
        .count();
    let (a, b) = (&a[..a.len() - end], &b[..b.len() - end]);
    if a.len().abs_diff(b.len()) > budget {
        return false;
    }
    let to = |n: usize| isize::try_from(n).unwrap_or(isize::MAX);
    let (n, m) = (to(a.len()), to(b.len()));
    let max = to(budget.min(a.len() + b.len()));
    let mut v = vec![0isize; usize::try_from(2 * max + 3).unwrap_or(0)];
    for d in 0..=max {
        for k in (-d..=d).step_by(2) {
            let i = usize::try_from(k + max + 1).unwrap_or(0);
            let mut x = if k == -d || (k != d && v[i - 1] < v[i + 1]) {
                v[i + 1]
            } else {
                v[i - 1] + 1
            };
            let mut y = x - k;
            while x < n && y >= 0 && y < m && a[x.unsigned_abs()] == b[y.unsigned_abs()] {
                x += 1;
                y += 1;
            }
            v[i] = x;
            if x == n && y == m {
                return true;
            }
        }
    }
    false
}

/// The merge of three texts that each end in `\n` (or are empty).
fn merge_lines(base: &str, head: &str, yours: &str) -> Merge {
    let lines: Vec<&str> = base.split_inclusive('\n').collect();
    let (head_lines, yours_lines): (Vec<&str>, Vec<&str>) = (
        head.split_inclusive('\n').collect(),
        yours.split_inclusive('\n').collect(),
    );
    if !within(&lines, &head_lines, EDIT_BUDGET) || !within(&lines, &yours_lines, EDIT_BUDGET) {
        return Merge::Overlap(vec![Region {
            line: 1,
            base: base.to_owned(),
            head: head.to_owned(),
            yours: yours.to_owned(),
        }]);
    }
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

/// Words added and removed from `old` to `new`, as a multiset difference: O(n), never a diff.
/// A word moved counts as neither.
#[must_use]
pub fn words_changed(old: &str, new: &str) -> (u32, u32) {
    let mut count: HashMap<&str, i64> = HashMap::new();
    for word in new.split_whitespace() {
        *count.entry(word).or_default() += 1;
    }
    for word in old.split_whitespace() {
        *count.entry(word).or_default() -= 1;
    }
    let (mut added, mut removed) = (0u32, 0u32);
    for n in count.into_values() {
        let n32 = u32::try_from(n.unsigned_abs()).unwrap_or(u32::MAX);
        if n > 0 {
            added = added.saturating_add(n32);
        } else {
            removed = removed.saturating_add(n32);
        }
    }
    (added, removed)
}

#[cfg(test)]
mod tests;
