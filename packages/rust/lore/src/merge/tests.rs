use super::*;

/// SplitMix64: a deterministic stream, so a failing case reproduces from its seed.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    fn below(&mut self, n: usize) -> usize {
        (self.next() % n.max(1) as u64) as usize
    }
}

fn join(lines: &[String]) -> String {
    lines.iter().map(|l| format!("{l}\n")).collect()
}

/// `lines` joined, ending in `\n` or not.
fn joined(lines: &[String], newline: bool) -> String {
    let text = join(lines);
    match text.strip_suffix('\n') {
        Some(cut) if !newline => cut.to_owned(),
        _ => text,
    }
}

/// A random edit of `base`: lines inserted (each unique, named by `tag`), removed or rewritten.
fn edit(rng: &mut Rng, base: &[String], tag: &str) -> (Vec<String>, Vec<String>) {
    let mut lines = base.to_vec();
    let mut inserted = Vec::new();
    for k in 0..1 + rng.below(3) {
        let mark = format!("{tag}-{k}");
        match rng.below(3) {
            0 if !lines.is_empty() => {
                let gone = lines.remove(rng.below(lines.len()));
                inserted.retain(|m| *m != gone);
            }
            1 if !lines.is_empty() => {
                let at = rng.below(lines.len());
                let gone = std::mem::replace(&mut lines[at], mark.clone());
                inserted.retain(|m| *m != gone);
                inserted.push(mark);
            }
            _ => {
                lines.insert(rng.below(lines.len() + 1), mark.clone());
                inserted.push(mark);
            }
        }
    }
    (lines, inserted)
}

fn text(m: &Merge) -> Option<&str> {
    match m {
        Merge::Clean { text, .. } => Some(text),
        Merge::Overlap(_) => None,
    }
}

#[test]
fn different_lines_merge_and_the_same_lines_overlap() {
    let base = "# Plan\na\nb\nc\n## What is new\nd\n";
    let head = "# Plan\na\nb\nc\n## What is new\nd\nAI\n";
    let yours = "# Plan\nA\nb\nc\n## What is new\nd\n";
    assert_eq!(
        merge(base, head, yours),
        Merge::Clean {
            text: "# Plan\nA\nb\nc\n## What is new\nd\nAI\n".into(),
            head_lines: 1,
            head_at: Some(6),
        }
    );
    let Merge::Overlap(regions) = merge(
        base,
        "# Plan\na\nB1\nc\n## What is new\nd\n",
        "# Plan\na\nB2\nc\n## What is new\nd\n",
    ) else {
        panic!("expected an overlap");
    };
    assert_eq!(
        regions,
        vec![Region {
            line: 3,
            base: "b\n".into(),
            head: "B1\n".into(),
            yours: "B2\n".into()
        }]
    );
    // Two insertions at the same place can't be ordered: an overlap with an empty base.
    let Merge::Overlap(regions) = merge("a\n", "a\nx\n", "a\ny\n") else {
        panic!("expected an overlap");
    };
    assert_eq!((regions[0].line, regions[0].base.as_str()), (2, ""));
    // The same change on both sides is one change.
    assert_eq!(
        text(&merge("a\nb\nc\n", "A\nb\nc\n", "A\nb\nC\n")),
        Some("A\nb\nC\n")
    );
    // No final newline.
    assert_eq!(text(&merge("a\nb", "z\na\nb", "a\nb!")), Some("z\na\nb!"));
    // A line added after a last line without `\n` stays its own line (L-1).
    assert_eq!(text(&merge("a\nb", "a\nb\nc", "A\nb")), Some("A\nb\nc"));
    assert_eq!(text(&merge("a\nb", "A\nb", "a\nb\nc")), Some("A\nb\nc"));
    // Only the final newline differs: no conflict, and the side that added it wins (L-4).
    assert_eq!(text(&merge("a\nb", "a\nb\nc", "A\nb\n")), Some("A\nb\nc\n"));
    assert_eq!(text(&merge("a\nb\n", "a\nb", "A\nb\n")), Some("A\nb"));
}

#[test]
fn trivial_merges_take_the_changed_side() {
    for seed in 0..2000u64 {
        let mut rng = Rng(seed);
        let base: Vec<String> = (0..rng.below(8)).map(|i| format!("l{i}")).collect();
        let (x, _) = edit(&mut rng, &base, "x");
        let (b, x) = (join(&base), join(&x));
        assert_eq!(text(&merge(&b, &b, &x)), Some(x.as_str()), "seed {seed}");
        assert_eq!(text(&merge(&b, &x, &b)), Some(x.as_str()), "seed {seed}");
        assert_eq!(text(&merge(&b, &x, &x)), Some(x.as_str()), "seed {seed}");
    }
}

/// 10 000 random pairs of edits: the merge is the same either way round, keeps every line
/// either side inserted, and each region's `head` is what the head holds at its line.
#[test]
fn merges_are_symmetric_lose_nothing_and_point_at_the_head() {
    let (mut cleans, mut overlaps) = (0, 0);
    for seed in 0..10_000u64 {
        let mut rng = Rng(seed);
        let base: Vec<String> = (0..rng.below(10)).map(|i| format!("l{i}")).collect();
        let (head, head_new) = edit(&mut rng, &base, "h");
        let (yours, yours_new) = edit(&mut rng, &base, "y");
        let ends = [rng.below(2) == 0, rng.below(2) == 0, rng.below(2) == 0];
        let (b, h, y) = (
            joined(&base, ends[0]),
            joined(&head, ends[1]),
            joined(&yours, ends[2]),
        );
        let one = merge(&b, &h, &y);
        let other = merge(&b, &y, &h);
        assert_eq!(text(&one), text(&other), "seed {seed}");
        match &one {
            Merge::Clean { text, .. } => {
                cleans += 1;
                let lines: Vec<&str> = text.lines().collect();
                for mark in head_new.iter().chain(&yours_new) {
                    assert!(lines.contains(&mark.as_str()), "seed {seed}: lost {mark}");
                }
                // Never two lines glued into one: every line is a base line or an inserted one.
                for line in &lines {
                    let known = base.iter().chain(&head_new).chain(&yours_new);
                    assert!(
                        known.into_iter().any(|l| l == line),
                        "seed {seed}: glued {line:?} in {text:?}"
                    );
                }
                // The ending follows the side that changed it.
                let ends = |s: &str| s.is_empty() || s.ends_with('\n');
                let want = if ends(&y) == ends(&b) {
                    ends(&h)
                } else {
                    ends(&y)
                };
                if !text.is_empty() {
                    assert_eq!(
                        text.ends_with('\n'),
                        want,
                        "seed {seed}: ending of {text:?}"
                    );
                }
            }
            Merge::Overlap(regions) => {
                overlaps += 1;
                for r in regions {
                    let full = if h.is_empty() || h.ends_with('\n') {
                        h.clone()
                    } else {
                        format!("{h}\n")
                    };
                    let at: String = full.split_inclusive('\n').skip(r.line - 1).collect();
                    assert!(at.starts_with(&r.head), "seed {seed}: {r:?} not in {h:?}");
                    assert_ne!(r.head, r.yours, "seed {seed}");
                }
            }
        }
    }
    assert!(
        cleans > 1000 && overlaps > 1000,
        "{cleans} clean, {overlaps} overlaps"
    );
}

#[test]
fn words_changed_counts_words_not_lines() {
    assert_eq!(
        words_changed("the old box keeps", "the new box keeps it"),
        (2, 1)
    );
    assert_eq!(words_changed("", "one two"), (2, 0));
    assert_eq!(words_changed("same", "same"), (0, 0));
}
