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
    let (mut cleans, mut overlaps, mut through) = (0, 0, 0);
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
        if b != h && b != y && h != y {
            through += 1;
        }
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
                // A base line either side deleted stays gone.
                for line in &base {
                    if !head.contains(line) || !yours.contains(line) {
                        assert!(
                            !lines.contains(&line.as_str()),
                            "seed {seed}: {line} came back"
                        );
                    }
                }
                // Order holds: base lines, and each side's own lines, keep their order.
                for side in [&base, &head, &yours] {
                    let kept: Vec<&str> = (lines.iter().copied())
                        .filter(|l| side.iter().any(|s| s == l))
                        .collect();
                    let mut want = side.iter().map(String::as_str).filter(|l| kept.contains(l));
                    assert!(
                        kept.iter().all(|l| want.next() == Some(*l)),
                        "seed {seed}: order of {text:?}"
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
        cleans > 1000 && overlaps > 1000 && through > 5000,
        "{cleans} clean, {overlaps} overlaps, {through} past the shortcuts"
    );
}

/// Edits to separate ranges (a kept line between them) always merge to both edits applied.
#[test]
fn edits_to_separate_ranges_merge_to_both() {
    for seed in 0..5000u64 {
        let mut rng = Rng(seed);
        let n = 3 + rng.below(12);
        let base: Vec<String> = (0..n).map(|i| format!("l{i}")).collect();
        // [a1, b1) for one side, [a2, b2) for the other, with b1 < a2.
        let a1 = rng.below(n - 2);
        let b1 = a1 + rng.below(n - 2 - a1);
        let a2 = b1 + 1 + rng.below(n - b1 - 1);
        let b2 = a2 + rng.below(n - a2 + 1);
        let swap = |range: (usize, usize), tag: &str, rng: &mut Rng| {
            let new: Vec<String> = (0..rng.below(3)).map(|k| format!("{tag}-{k}")).collect();
            let mut lines = base.clone();
            lines.splice(range.0..range.1, new.clone());
            (lines, new)
        };
        let (first, first_new) = swap((a1, b1), "p", &mut rng);
        let (second, second_new) = swap((a2, b2), "q", &mut rng);
        let mut want = base.clone();
        want.splice(a2..b2, second_new);
        want.splice(a1..b1, first_new);
        let (b, x, y, w) = (join(&base), join(&first), join(&second), join(&want));
        assert_eq!(
            text(&merge(&b, &x, &y)),
            Some(w.as_str()),
            "seed {seed}: {b:?} {x:?} {y:?}"
        );
        assert_eq!(text(&merge(&b, &y, &x)), Some(w.as_str()), "seed {seed}");
    }
}

/// Lines from a small repeating set, where the diff has many equal choices: merges stay
/// symmetric, and a clean one holds only lines either side has.
#[test]
fn repeating_lines_merge_the_same_either_way() {
    let words = ["", "-", "a"];
    for seed in 0..5000u64 {
        let mut rng = Rng(seed);
        let n = rng.below(8);
        let base: Vec<String> = (0..n).map(|_| words[rng.below(3)].to_owned()).collect();
        let edited = |rng: &mut Rng| {
            let mut lines = base.clone();
            for _ in 0..1 + rng.below(3) {
                let at = rng.below(lines.len() + 1);
                if rng.below(2) == 0 && at < lines.len() {
                    lines.remove(at);
                } else {
                    lines.insert(at, words[rng.below(3)].to_owned());
                }
            }
            lines
        };
        let (head, yours) = (edited(&mut rng), edited(&mut rng));
        let (b, h, y) = (join(&base), join(&head), join(&yours));
        let one = merge(&b, &h, &y);
        assert_eq!(text(&one), text(&merge(&b, &y, &h)), "seed {seed}");
        if let Some(t) = text(&one) {
            assert!(t.lines().all(|l| words.contains(&l)), "seed {seed}: {t:?}");
            assert!(t.is_empty() || t.ends_with('\n'));
        }
    }
}

/// The budget check agrees with the edit distance from the longest common subsequence.
#[test]
fn the_edit_budget_counts_edits_exactly() {
    for seed in 0..3000u64 {
        let mut rng = Rng(seed);
        let lines = |rng: &mut Rng| -> Vec<&str> {
            (0..rng.below(9))
                .map(|_| ["a", "b", "c"][rng.below(3)])
                .collect()
        };
        let (a, b) = (lines(&mut rng), lines(&mut rng));
        let mut lcs = vec![vec![0usize; b.len() + 1]; a.len() + 1];
        for i in 0..a.len() {
            for j in 0..b.len() {
                lcs[i + 1][j + 1] = if a[i] == b[j] {
                    lcs[i][j] + 1
                } else {
                    lcs[i][j + 1].max(lcs[i + 1][j])
                };
            }
        }
        let d = a.len() + b.len() - 2 * lcs[a.len()][b.len()];
        for budget in 0..12 {
            assert_eq!(
                super::within(&a, &b, budget),
                d <= budget,
                "seed {seed}: {a:?} {b:?} d {d} budget {budget}"
            );
        }
    }
}

/// A full rewrite of a 1 MB note is handed back whole, fast, instead of diffed for minutes;
/// a small edit on each side of the same note still merges.
#[test]
fn a_one_megabyte_rewrite_is_bounded() {
    let note = |tag: &str| -> String {
        (0..20_000)
            .map(|i| format!("{tag} line {i} of a long note, with some words in it\n"))
            .collect()
    };
    let (base, head, yours) = (note("b"), note("h"), note("y"));
    assert!(base.len() > 1_000_000);
    let started = std::time::Instant::now();
    let Merge::Overlap(regions) = merge(&base, &head, &yours) else {
        panic!("a rewrite on both sides can't merge");
    };
    assert_eq!((regions.len(), regions[0].line), (1, 1));
    assert_eq!(words_changed(&base, &head), (20_000, 20_000));
    let mut small_head = base.clone();
    small_head.insert_str(0, "first\n");
    let mut small_yours = base.clone();
    small_yours.push_str("last\n");
    let Merge::Clean { text, .. } = merge(&base, &small_head, &small_yours) else {
        panic!("edits at both ends merge");
    };
    assert!(text.starts_with("first\n") && text.ends_with("last\n"));
    let took = started.elapsed();
    assert!(took < std::time::Duration::from_secs(5), "took {took:?}");
}

#[test]
fn words_changed_counts_words_not_lines() {
    assert_eq!(
        words_changed("a b c", "c b a"),
        (0, 0),
        "a move is no change"
    );
    assert_eq!(
        words_changed("the old box keeps", "the new box keeps it"),
        (2, 1)
    );
    assert_eq!(words_changed("", "one two"), (2, 0));
    assert_eq!(words_changed("same", "same"), (0, 0));
}

/// A region at the end of a text without a final newline keeps that text's own ending, and a
/// merge never prints note text in `Debug`.
#[test]
fn regions_keep_endings_and_debug_hides_text() {
    let Merge::Overlap(regions) = merge("a\nb", "a\nsecret", "a\nC") else {
        panic!("expected an overlap");
    };
    assert_eq!(
        (
            regions[0].base.as_str(),
            regions[0].head.as_str(),
            regions[0].yours.as_str()
        ),
        ("b", "secret", "C")
    );
    let shown = format!(
        "{:?} {:?}",
        Merge::Overlap(regions),
        merge("a\n", "secret\n", "a\n")
    );
    assert!(!shown.contains("secret"), "{shown}");
}

/// The costly case: 20 000 lines with exactly `EDIT_BUDGET` scattered edits on each side still
/// merges, and one more edit on a side hands the whole note back as one region. Both stay
/// within a bound (time them in release: `cargo test --release costly`).
#[test]
fn the_costly_case_at_and_past_the_budget() {
    let base: Vec<String> = (0..20_000).map(|i| format!("line {i}")).collect();
    // `n` insertions (one edit each), every 9 lines; the other side's sit 4 lines further on.
    let inserted = |n: usize, offset: usize, tag: &str| {
        let mut lines = base.clone();
        for k in (0..n).rev() {
            lines.insert(k * 9 + offset, format!("{tag} {k}"));
        }
        lines
    };
    let b = join(&base);
    for (n, clean) in [(EDIT_BUDGET, true), (EDIT_BUDGET + 1, false)] {
        let (h, y) = (join(&inserted(n, 0, "h")), join(&inserted(n, 4, "y")));
        let started = std::time::Instant::now();
        let merged = merge(&b, &h, &y);
        let took = started.elapsed();
        eprintln!("{n} edits a side: {took:?}");
        assert!(
            took < std::time::Duration::from_secs(20),
            "{n}: took {took:?}"
        );
        match (merged, clean) {
            (Merge::Clean { text, .. }, true) => {
                assert_eq!(text.lines().count(), 20_000 + 2 * n);
                assert!(text.contains("h 0\n") && text.contains(&format!("y {}\n", n - 1)));
            }
            (Merge::Overlap(regions), false) => {
                assert_eq!(regions.len(), 1);
                let r = &regions[0];
                assert_eq!((r.line, &r.base, &r.head, &r.yours), (1, &b, &h, &y));
            }
            (other, _) => panic!("{n} edits: {other:?}"),
        }
    }
}

/// Past the budget with both texts the same length, the budget check can't stop early on the
/// length difference: it runs its whole loop, and still stays fast.
#[test]
fn past_the_budget_at_the_same_length_is_bounded() {
    let base: Vec<String> = (0..20_000).map(|i| format!("line {i}")).collect();
    let mut head = base.clone();
    // Each rewritten line is two edits (a delete and an insert).
    for k in 0..=EDIT_BUDGET / 2 {
        head[k * 9] = format!("h {k}");
    }
    let (b, h) = (join(&base), join(&head));
    let y = b.replace("line 5\n", "line five\n");
    let started = std::time::Instant::now();
    let merged = merge(&b, &h, &y);
    let took = started.elapsed();
    eprintln!("same length, past the budget: {took:?}");
    assert!(took < std::time::Duration::from_secs(20), "took {took:?}");
    let Merge::Overlap(regions) = merged else {
        panic!("past the budget is one whole region");
    };
    assert_eq!((regions.len(), &regions[0].head), (1, &h));
}
