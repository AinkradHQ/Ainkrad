//! What a project's sessions did, newest last (`GET /projects/{id}/timeline`), read from what
//! Core keeps already: each session's start, its history rows (prompts, questions, answers, turn
//! ends, failures) and, from the event log, its end and its pull requests.

use ainkrad_protocol::api::{Timeline, TimelineEvent, TimelineKind};
use laravel::db::{self, col};
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde_json::Value;

use crate::http::errors::problem;
use crate::models::{Event, Project, Session};
use crate::sessions::title_for;

/// The most events one page holds.
pub const PAGE: u32 = 200;
/// Logged by `session_machine::open_pr` when a session's pull request is new.
pub const PR_OPENED: &str = "session.pr_opened";
/// Where pull request events sort among a session's events of the same millisecond: after its
/// history rows (whose seq stays far below), opened before merged.
const OPENED_ORDER: i64 = 1 << 40;
const MERGED_ORDER: i64 = 1 << 41;
/// The history rows the timeline shows.
const ROW_KINDS: [&str; 5] = ["user", "ask", "answer", "turn_end", "state"];

/// Where an event sits: its time in milliseconds, its session, and its place in that session at
/// that time. Its text form is the `next` cursor.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
struct Key(i64, String, i64);

impl Key {
    fn to_cursor(&self) -> String {
        format!("{}:{}:{}", self.0, self.1, self.2)
    }

    fn parse(cursor: &str) -> Option<Self> {
        let mut parts = cursor.splitn(3, ':');
        let at = parts.next()?.parse().ok()?;
        let session = parts.next()?.to_owned();
        Some(Self(at, session, parts.next()?.parse().ok()?))
    }
}

#[derive(db::FromRow)]
struct Row {
    session_id: String,
    seq: i64,
    at: Timestamp,
    kind: String,
    data: Value,
}

#[derive(db::FromRow)]
struct Ended {
    subject: String,
    at: Timestamp,
}

/// Up to `limit` of the events of the last `days` days before `before` (a `next` cursor), the
/// newest last.
pub async fn page(
    project: &Project,
    days: u32,
    before: Option<&str>,
    limit: u32,
) -> laravel::Result<Timeline> {
    let before = match before {
        Some(cursor) => {
            Some(Key::parse(cursor).ok_or_else(|| problem(422, "That cursor can't be read."))?)
        }
        None => None,
    };
    let since = laravel::now().timestamp() - (i64::from(days) * 24).hours();
    let sessions = Session::query()
        .filter(Session::project_id.eq(&project.id) & Session::deleted_at.is_null())
        .get()
        .await?;
    let ids: Vec<String> = sessions.iter().map(|s| s.id.clone()).collect();
    let title = |id: &str| {
        (sessions.iter().find(|s| s.id == id)).map_or_else(String::new, |s| s.title.clone())
    };
    let event = |at: Timestamp, kind, session_id: &str| TimelineEvent {
        at,
        kind,
        session_id: session_id.to_owned().into(),
        session_title: title(session_id),
        repo: None,
        detail: None,
        number: None,
    };
    let mut events: Vec<(Key, TimelineEvent)> = Vec::new();
    let mut push = |order: i64, event: TimelineEvent| {
        let key = Key(
            event.at.as_millisecond(),
            event.session_id.to_string(),
            order,
        );
        events.push((key, event));
    };

    for session in sessions.iter().filter(|s| s.created_at >= since) {
        push(
            0,
            event(session.created_at, TimelineKind::Started, &session.id),
        );
    }
    let rows: Vec<Row> = db::table("session_updates")
        .filter(col("session_id").is_in(&ids) & col("kind").is_in(ROW_KINDS) & col("at").ge(since))
        .get()
        .await?;
    for row in rows {
        let text = |value: &Value| value.as_str().map(str::to_owned);
        let (kind, detail) = match row.kind.as_str() {
            "user" => (
                TimelineKind::Working,
                text(&row.data["text"]).map(|t| title_for(&t)),
            ),
            "ask" => (TimelineKind::Asked, text(&row.data["tool_call"]["title"])),
            "answer" => (TimelineKind::Answered, None),
            "turn_end" => (TimelineKind::Ready, None),
            "state" if row.data["state"] == "failed" => {
                (TimelineKind::Failed, text(&row.data["error"]))
            }
            _ => continue,
        };
        push(
            row.seq,
            TimelineEvent {
                detail,
                ..event(row.at, kind, &row.session_id)
            },
        );
    }
    // The log keeps a week at least; older ends and pull requests drop out of a longer view.
    let opened = Event::query()
        .filter(Event::kind.eq(PR_OPENED) & Event::subject.is_in(&ids) & Event::at.ge(since))
        .get()
        .await?;
    for opened in opened {
        let data = &opened.data;
        push(
            OPENED_ORDER + opened.seq,
            TimelineEvent {
                repo: data["repo"].as_str().map(str::to_owned),
                detail: data["url"].as_str().map(str::to_owned),
                number: data["number"].as_u64(),
                ..event(opened.at, TimelineKind::PrOpened, &opened.subject)
            },
        );
    }
    // Merges come from the repos' facts (cached, like the page's): a merged pull request whose
    // branch a session of this project made in that repo. Facts GitHub can't give leave them out.
    if let Ok(facts) = crate::project_facts::facts(project, false).await {
        for (index, repo) in (0_i64..).zip(&facts.repos) {
            for pr in repo
                .merged_pull_requests
                .iter()
                .filter(|pr| pr.merged_at >= since)
            {
                let made = |s: &&Session| {
                    (s.branches.0.iter()).any(|b| {
                        b.name == pr.branch && b.repo.as_deref().is_none_or(|r| r == repo.repo)
                    })
                };
                let Some(session) = sessions.iter().find(made) else {
                    continue;
                };
                // Per repo, so two repos' pull requests of the same number merged in the same
                // millisecond never share a key (and the cursor between them).
                let number = i64::try_from(pr.number).unwrap_or(0) & 0xFFFF_FFFF;
                push(
                    MERGED_ORDER + (index << 32) + number,
                    TimelineEvent {
                        repo: Some(repo.repo.clone()),
                        detail: Some(pr.url.clone()),
                        number: Some(pr.number),
                        ..event(pr.merged_at, TimelineKind::PrMerged, &session.id)
                    },
                );
            }
        }
    }
    // The first `session.updated` that says ended is the end; later ones are renames.
    let ended: Vec<Ended> = db::table("events")
        .select(("subject", col("at").min().alias("at")))
        .filter(
            col("kind").eq("session.updated")
                & col("data->state").eq("ended")
                & col("subject").is_in(&ids),
        )
        .group_by(["subject"])
        .get()
        .await?;
    for ended in ended.into_iter().filter(|e| e.at >= since) {
        push(
            i64::MAX,
            event(ended.at, TimelineKind::Done, &ended.subject),
        );
    }

    events.retain(|(key, _)| before.as_ref().is_none_or(|before| key < before));
    events.sort_by(|a, b| a.0.cmp(&b.0));
    let start = events.len().saturating_sub(limit.clamp(1, PAGE) as usize);
    let next = (start > 0).then(|| events[start].0.to_cursor());
    Ok(Timeline {
        events: events.drain(start..).map(|(_, event)| event).collect(),
        next,
    })
}
