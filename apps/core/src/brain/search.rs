//! Searching the record: by its words, and with the local model ([`meaning`]) by what was meant.

use ainkrad_protocol::api;
use laravel::db;
use laravel::time::Timestamp;
use serde_json::Value;

use super::meaning::{self, literal};
use crate::lore::search::{START, STOP, marked};

/// The best matches kept from each side, by words and by meaning, before the two are mixed.
const POOL: i64 = 50;
/// How far (cosine distance) a row may be from a search and still match by meaning. A search is
/// farther from a message than two messages are from each other (`record::SAME`). e5's scores
/// are crowded, so this alone can't tell a match from a near miss. Measured on the owner's own
/// turns (2026-12-29): a real rewording is 0.10 to 0.16 from its row, unrelated rows of the same
/// work are around 0.19, and a search the record has nothing on is beyond 0.21 from everything.
/// This drops the searches nothing answers; [`MARGIN`] then keeps only the nearest rows.
const FAR: f64 = 0.18;
/// How much farther than the nearest row a row may be and still match by meaning.
const MARGIN: f64 = 0.04;

#[derive(db::FromRow)]
struct Hit {
    session_id: String,
    session_title: String,
    project_id: String,
    seq: i64,
    at: Timestamp,
    origin: String,
    snippet: String,
}

/// What was said in AI Sessions that matches `q`, best first. By words `q` is read as a web
/// search, the person's own words over the agent's over tool calls, then the newest. With the
/// model, the rows nearest to what `q` means match too ([`FAR`], [`MARGIN`]), and the two lists
/// are mixed by place (reciprocal rank fusion): a row both find comes first. In one project with `project`.
/// Deleted sessions are left out.
pub async fn hits(
    q: &str,
    project: Option<&str>,
    limit: u64,
) -> laravel::Result<Vec<api::RecordHit>> {
    let limit = i64::try_from(limit).unwrap_or(100);
    let options = format!("StartSel={START},StopSel={STOP}");
    // In both, the tsquery is written inline (not in a CTE) so the planner matches it to the GIN
    // index. The vector side reads every vector of the model: exact, and fast enough without an
    // index (0.3 s over 300 000 rows, the 2026-12-29 spike).
    let hits = match meaning::ready().await? {
        Some(model) => {
            let (name, vector) = (model.name, literal(&model.query(q).await?));
            db::query!(
                "WITH words AS (
                   SELECT r.session_id, r.seq, r.origin,
                          row_number() OVER (ORDER BY ts_rank(r.search, websearch_to_tsquery('english', {q})) DESC, r.at DESC) AS place
                   FROM brain_record r JOIN sessions s ON s.id = r.session_id
                   WHERE r.search @@ websearch_to_tsquery('english', {q})
                     AND s.deleted_at IS NULL
                     AND ({project}::text IS NULL OR s.project_id = {project})
                   ORDER BY place LIMIT {POOL}),
                 near AS (
                   SELECT r.session_id, r.seq, r.origin, r.at, m.embedding <=> {vector}::halfvec AS far
                   FROM brain_meaning m JOIN brain_record r USING (session_id, seq, origin)
                        JOIN sessions s ON s.id = r.session_id
                   WHERE m.model = {name} AND m.embedding <=> {vector}::halfvec <= {FAR}
                     AND s.deleted_at IS NULL
                     AND ({project}::text IS NULL OR s.project_id = {project})),
                 meant AS (
                   SELECT session_id, seq, origin, row_number() OVER (ORDER BY far, at DESC) AS place
                   FROM near WHERE far <= (SELECT min(far) FROM near) + {MARGIN}
                   ORDER BY place LIMIT {POOL}),
                 best AS (
                   SELECT session_id, seq, origin, sum(1.0 / (60 + place)) AS score
                   FROM (SELECT * FROM words UNION ALL SELECT * FROM meant) found
                   GROUP BY session_id, seq, origin)
                 SELECT r.session_id, s.title AS session_title, s.project_id, r.seq, r.at, r.origin,
                        ts_headline('english', r.body, websearch_to_tsquery('english', {q}), {options}) AS snippet
                 FROM best JOIN brain_record r USING (session_id, seq, origin) JOIN sessions s ON s.id = r.session_id
                 ORDER BY best.score DESC, r.at DESC LIMIT {limit}"
            )
            .select_as::<Hit>()
            .await?
        }
        None => {
            db::query!(
                "WITH best AS (
                   SELECT r.session_id, s.title AS session_title, s.project_id, r.seq, r.at, r.origin, r.body,
                          ts_rank(r.search, websearch_to_tsquery('english', {q})) AS score
                   FROM brain_record r JOIN sessions s ON s.id = r.session_id
                   WHERE r.search @@ websearch_to_tsquery('english', {q})
                     AND s.deleted_at IS NULL
                     AND ({project}::text IS NULL OR s.project_id = {project})
                   ORDER BY score DESC, r.at DESC
                   LIMIT {limit})
                 SELECT session_id, session_title, project_id, seq, at, origin,
                        ts_headline('english', body, websearch_to_tsquery('english', {q}), {options}) AS snippet
                 FROM best ORDER BY score DESC, at DESC"
            )
            .select_as::<Hit>()
            .await?
        }
    };
    Ok(hits
        .into_iter()
        .filter_map(|hit| {
            let (snippet, ranges) = marked(&hit.snippet);
            Some(api::RecordHit {
                session_id: hit.session_id.into(),
                session_title: hit.session_title,
                project_id: hit.project_id.into(),
                seq: hit.seq.max(0) as u64,
                at: hit.at,
                origin: serde_json::from_value(Value::String(hit.origin)).ok()?,
                snippet,
                ranges,
            })
        })
        .collect())
}
