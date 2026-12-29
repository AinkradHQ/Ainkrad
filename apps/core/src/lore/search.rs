//! Search (Postgres full text with `websearch_to_tsquery` and `ts_headline`, `pg_trgm` for titles),
//! and the notes that link to a note or mention its title.

use std::collections::HashMap;

use ainkrad_lore::utf16_len;
use ainkrad_protocol::api;
use laravel::db;
use regex::Regex;
use unicode_segmentation::UnicodeSegmentation;

use super::summaries;
use crate::models::Note;

/// Marks around a match in `ts_headline`'s answer: control characters never stored in a note.
pub(crate) const START: char = '\u{1}';
pub(crate) const STOP: char = '\u{2}';
/// The longest snippet line, in characters.
const LINE: usize = 200;
/// How much of a body the snippet reads: as much as `notes.search` indexes (its migration).
const INDEXED: i32 = 100_000;
/// How close a title must be to the query, as `pg_trgm` word similarity, to match by likeness:
/// a typo or two, or the `[[` picker's first letters. The one threshold both searches use; `<%`
/// (0.6 by default) only lets the trigram index find the candidates.
const FUZZY: f64 = 0.7;
/// The most hits that get a highlighted line; the rest show their preview. A headline reads up
/// to [`INDEXED`] characters of each body.
const HIGHLIGHTED: i64 = 30;
/// The most links or mentions shown.
const MOST: usize = 50;

#[derive(db::FromRow)]
struct Hit {
    id: String,
    snippet: Option<String>,
}

/// Notes matching `q`, best first: exact titles, then rank plus title likeness. With `titles`,
/// `exact` keeps only notes titled `q` (any case), newest first.
pub async fn search(
    q: &str,
    titles: bool,
    exact: bool,
    trashed: bool,
    limit: u64,
) -> laravel::Result<Vec<api::NoteHit>> {
    let limit = i64::try_from(limit).unwrap_or(100);
    let like = format!("%{}%", like_escaped(q));
    let options = format!("StartSel={START},StopSel={STOP},HighlightAll=true");
    let hits = if titles {
        db::query!(
            "SELECT id, NULL AS snippet FROM notes
             WHERE ({trashed} OR deleted_at IS NULL)
               AND (NOT {exact} OR lower(title) = lower({q}))
               AND (lower(title) LIKE lower({like})
                    OR (lower({q}) <% lower(title) AND word_similarity(lower({q}), lower(title)) >= {FUZZY}))
             ORDER BY lower(title) = lower({q}) DESC, starts_with(lower(title), lower({q})) DESC,
                      word_similarity(lower({q}), lower(title)) DESC, updated_at DESC
             LIMIT {limit}"
        )
        .select_as::<Hit>()
        .await?
    } else {
        // The tsquery is written inline (not in a CTE) so the planner matches it to the GIN index
        // on notes.search; e2e step 12 checks the plan.
        db::query!(
            "WITH best AS (
               SELECT n.id, n.title, n.body, n.updated_at,
                      (lower(n.title) = lower({q})) AS exact,
                      ts_rank(n.search, websearch_to_tsquery('english', {q}))
                        + word_similarity(lower({q}), lower(n.title)) AS score
               FROM notes n
               WHERE ({trashed} OR n.deleted_at IS NULL)
                 AND (n.search @@ websearch_to_tsquery('english', {q})
                      OR lower(n.title) LIKE lower({like})
                      OR (lower({q}) <% lower(n.title) AND word_similarity(lower({q}), lower(n.title)) >= {FUZZY}))
               ORDER BY exact DESC, score DESC, n.updated_at DESC
               LIMIT {limit}),
             placed AS (SELECT best.*, row_number() OVER (ORDER BY exact DESC, score DESC, updated_at DESC) AS place FROM best)
             SELECT id, CASE WHEN place <= {HIGHLIGHTED} THEN ts_headline('english',
                      title || E'\\n' || regexp_replace(left(body, {INDEXED}), '^[ \\t]*(#{{1,6}}[ \\t]+|[-*][ \\t]+\\[[ xX]\\][ \\t]+|[-*][ \\t]+|>[ \\t]+)', '', 'gn'),
                      websearch_to_tsquery('english', {q}), {options}) END AS snippet
             FROM placed ORDER BY place"
        )
        .select_as::<Hit>()
        .await?
    };
    let ids: Vec<&str> = hits.iter().map(|h| h.id.as_str()).collect();
    // A note deleted between the two queries just drops out: hits are matched by id.
    let mut shown: HashMap<String, api::NoteSummary> = summaries(&in_order(&ids).await?)
        .await?
        .into_iter()
        .map(|n| (n.id.to_string(), n))
        .collect();
    Ok(hits
        .iter()
        .filter_map(|hit| {
            let note = shown.remove(&hit.id)?;
            let (snippet, ranges) = match hit.snippet.as_deref() {
                Some(raw) => matched_line(raw, &note.title),
                None => (note.preview.clone(), Vec::new()),
            };
            Some(api::NoteHit {
                note,
                snippet,
                ranges,
            })
        })
        .collect())
}

/// The line of a highlighted `title \n body` that matched best (most marks; a body line over the
/// title), cut to about [`LINE`] characters around its first match. The title when none did.
fn matched_line(raw: &str, title: &str) -> (String, Vec<[u32; 2]>) {
    let marks = |line: &str| line.matches(START).count();
    let mut lines = raw.split('\n');
    let first = lines.next().unwrap_or_default();
    let best = lines
        .filter(|l| marks(l) > 0 && !marked(l).0.eq_ignore_ascii_case(title.trim()))
        .fold(None::<&str>, |best, l| match best {
            Some(b) if marks(b) >= marks(l) => Some(b),
            _ => Some(l),
        })
        .unwrap_or(first);
    // Cut on grapheme boundaries, so an accent or an emoji is never split.
    let graphemes: Vec<&str> = best.graphemes(true).collect();
    let at = (graphemes.iter())
        .position(|g| g.contains(START))
        .unwrap_or(0);
    let from = at.saturating_sub(LINE / 3);
    let to = (from + LINE).min(graphemes.len());
    let mut cut = graphemes[from..to].concat();
    if from > 0 {
        cut.insert(0, '…');
    }
    if to < graphemes.len() {
        cut.push('…');
    }
    let (text, ranges) = marked(&cut);
    if text.is_empty() {
        return (title.to_owned(), Vec::new());
    }
    (text, ranges)
}

/// The notes with these ids, in this order.
async fn in_order(ids: &[&str]) -> laravel::Result<Vec<Note>> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    let mut by_id: HashMap<String, Note> = Note::query()
        .filter(Note::id.is_in(ids.iter().copied()))
        .get()
        .await?
        .into_iter()
        .map(|n| (n.id.clone(), n))
        .collect();
    Ok(ids.iter().filter_map(|id| by_id.remove(*id)).collect())
}

fn like_escaped(s: &str) -> String {
    s.replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_")
}

/// `ts_headline`'s text on one line, without inline Markdown, and where its marks were (UTF-16).
pub(crate) fn marked(raw: &str) -> (String, Vec<[u32; 2]>) {
    let chars: Vec<char> = raw.chars().collect();
    let (mut out, mut ranges, mut start) = (String::new(), Vec::new(), None);
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        let pair = chars.get(i + 1).copied();
        i += 1;
        match c {
            START => start = Some(utf16_len(&out)),
            STOP => {
                if let Some(s) = start.take() {
                    ranges.push([s, utf16_len(&out)]);
                }
            }
            '[' | ']' | '*' if pair == Some(c) => i += 1,
            '`' => {}
            c if c.is_whitespace() => {
                if !out.is_empty() && !out.ends_with(' ') {
                    out.push(' ');
                }
            }
            c => out.push(c),
        }
    }
    let trimmed = out.trim_end().to_owned();
    let end = utf16_len(&trimmed);
    for r in &mut ranges {
        r[1] = r[1].min(end);
    }
    ranges.retain(|r| r[0] < r[1]);
    (trimmed, ranges)
}

/// A line on its own, trimmed, with `spans` (byte ranges of the untrimmed line's trimmed text)
/// as UTF-16 ranges; `None` without a span.
fn hit(line: &str, spans: Vec<std::ops::Range<usize>>) -> Option<(String, Vec<[u32; 2]>)> {
    if spans.is_empty() {
        return None;
    }
    let at = |byte: usize| utf16_len(&line[..byte]);
    let ranges = spans.iter().map(|r| [at(r.start), at(r.end)]).collect();
    Some((line.to_owned(), ranges))
}

/// The line, where it links to `title_key` as `[[…]]`.
fn link_hit(line: &str, title_key: &str) -> Option<(String, Vec<[u32; 2]>)> {
    let line = line.trim();
    let spans = (ainkrad_lore::links(line).into_iter())
        .filter(|l| l.title.to_lowercase() == title_key)
        .map(|l| l.range)
        .collect();
    hit(line, spans)
}

/// The line, where `mention` (from [`mention_of`]) finds the title as whole words.
fn mention_hit(line: &str, mention: &Regex) -> Option<(String, Vec<[u32; 2]>)> {
    let line = line.trim();
    let spans = (mention.captures_iter(line))
        .filter_map(|c| c.get(1))
        .map(|m| m.range())
        .collect();
    hit(line, spans)
}

/// The title as whole words, in any case.
fn mention_of(title_key: &str) -> laravel::Result<Regex> {
    let pattern = format!(r"(?i)(?:^|\W)({})(?:\W|$)", regex::escape(title_key));
    Regex::new(&pattern).map_err(|error| laravel::Error::msg(error.to_string()))
}

#[derive(db::FromRow)]
struct Linking {
    from_id: String,
    line: String,
}

/// The live notes that link to `note`, and those that mention its title without a link.
pub async fn links(note: &Note) -> laravel::Result<api::NoteLinks> {
    // Postgres lowercases the key, as it does `note_links.title_key`.
    let key = db::query!("SELECT lower({note.title})")
        .scalar::<String>()
        .await?
        .unwrap_or_default();
    let linking = db::query!(
        "SELECT DISTINCT ON (l.from_id) l.from_id, l.line FROM note_links l
         JOIN notes f ON f.id = l.from_id
         WHERE l.title_key = {key} AND f.deleted_at IS NULL AND f.id <> {note.id}
         ORDER BY l.from_id, l.position"
    )
    .select_as::<Linking>()
    .await?;
    let ids: Vec<&str> = linking.iter().map(|l| l.from_id.as_str()).collect();
    let mut from = in_order(&ids).await?;
    from.sort_by_key(|a| std::cmp::Reverse(a.updated_at));
    from.truncate(MOST);
    let shown = summaries(&from).await?;
    let linked = from
        .iter()
        .zip(shown)
        .filter_map(|(n, summary)| {
            let line = &linking.iter().find(|l| l.from_id == n.id)?.line;
            let (snippet, ranges) = link_hit(line, &key)?;
            Some(api::NoteHit {
                note: summary,
                snippet,
                ranges,
            })
        })
        .collect();

    // ponytail: a LIKE over every live body, no index; fine for one person's notes. Add a
    // trigram index on lower(body) when Linked gets slow.
    let like = format!("%{}%", like_escaped(&key));
    let mentioning = Note::query()
        .filter(
            Note::deleted_at.is_null()
                & Note::id.ne(&note.id)
                & db::raw!("lower(body) LIKE {like}")
                & Note::id.is_not_in(
                    db::table("note_links")
                        .select(["from_id"])
                        .filter(db::col("title_key").eq(&key)),
                ),
        )
        .latest(Note::updated_at)
        .limit(200)
        .get()
        .await?;
    let mention = mention_of(&key)?;
    let mut hits = Vec::new();
    let mut mentioned_notes = Vec::new();
    for n in mentioning {
        let found = (n.body.lines()).find_map(|l| mention_hit(l, &mention));
        if let Some(hit) = found {
            hits.push(hit);
            mentioned_notes.push(n);
            if hits.len() == MOST {
                break;
            }
        }
    }
    let shown = summaries(&mentioned_notes).await?;
    let mentioned = hits
        .into_iter()
        .zip(shown)
        .map(|((snippet, ranges), note)| api::NoteHit {
            note,
            snippet,
            ranges,
        })
        .collect();
    Ok(api::NoteLinks { linked, mentioned })
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    #[test]
    fn headlines_lose_markdown_and_keep_their_marks() {
        let raw = "\u{1}Roll\u{2} \u{1}back\u{2} with [[the runbook]] **now**\n`x`  ok";
        let (text, ranges) = marked(raw);
        assert_eq!(text, "Roll back with the runbook now x ok");
        assert_eq!(ranges, vec![[0, 4], [5, 9]]);
        let (line, ranges) =
            link_hit("  See [[Release 2.4 checklist]].", "release 2.4 checklist").unwrap();
        assert_eq!(
            (line.as_str(), ranges),
            ("See [[Release 2.4 checklist]].", vec![[4, 29]])
        );
        let mention = mention_of("release 2.4 checklist").unwrap();
        let (_, ranges) = mention_hit("During the Release 2.4 checklist window", &mention).unwrap();
        assert_eq!(ranges, vec![[11, 32]]);
        assert!(mention_hit("prerelease 2.4 checklists", &mention).is_none());
    }

    #[test]
    fn snippets_are_cut_between_graphemes() {
        let accented = "e\u{301}".repeat(150);
        let raw = format!("Title\n{accented} {START}word{STOP} {accented}");
        let (text, ranges) = matched_line(&raw, "Title");
        let after = text.trim_start_matches('…');
        assert!(!after.starts_with('\u{301}'), "{text:?}");
        assert!(!text.trim_end_matches('…').ends_with('e'), "{text:?}");
        let [s, e] = ranges[0];
        let units: Vec<u16> = text.encode_utf16().collect();
        assert_eq!(
            String::from_utf16_lossy(&units[s as usize..e as usize]),
            "word"
        );
    }
}
