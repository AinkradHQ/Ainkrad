//! AI sessions: creating one picks its machine and branch, records `session.created`, and sends
//! `session.start` to the machine, now if it is linked, else when it next says hello.

use ainkrad_protocol::api::{SessionState, Update};
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, SessionStart};
use laravel::db;
use laravel::model::{create, update};

use crate::event_log;
use crate::http::errors::problem;
use crate::hub::{Hub, NoReply};
use crate::logins;
use crate::models::{Device, Kind, Project, Session, State};
use crate::session_state::{self, Action, Input, Snapshot};
use crate::session_updates;

/// A session to create, already validated.
pub struct NewSession {
    pub project: Project,
    pub agent: String,
    pub prompt: String,
    pub runner_id: Option<String>,
    pub branch: Option<String>,
    pub mode: Option<String>,
    pub model: Option<String>,
}

/// Creates a session and sends its start to the machine.
pub async fn create(new: NewSession) -> laravel::Result<Session> {
    let hub = laravel::resolve::<Hub>().await?;
    let runner_id = pick_runner(&hub, new.runner_id.or(new.project.runner_id.clone())).await?;
    let taken = branches_on_repo(&new.project).await?;
    let branch = match new.branch {
        Some(branch) if taken.contains(&branch) => {
            return Err(problem(
                422,
                "Another session on this repo already uses that branch.",
            ));
        }
        Some(branch) => branch,
        None => free_branch(&taken, &branch_for(&new.prompt)),
    };
    let session = db::transaction(async |_| {
        let session = create!(Session {
            id: String::from(SessionId::generate()),
            project_id: new.project.id.clone(),
            runner_id: runner_id.clone(),
            agent: new.agent.clone(),
            title: title_for(&new.prompt),
            state: State::Starting,
            mode: new.mode.clone(),
            model: new.model.clone(),
            branch: branch.clone(),
            // `HEAD` is the repo's default branch, for a project that names none.
            base: new
                .project
                .default_branch
                .clone()
                .unwrap_or_else(|| "HEAD".into()),
            prompt: new.prompt.clone(),
        })
        .await?;
        event_log::append("session.created", &session.id, session.to_api()).await?;
        Ok(session)
    })
    .await?;
    // Offline: it stays `starting` and goes out on the machine's next hello.
    hub.send(
        &session.runner_id,
        start_frame(&session, new.project.repo_url.clone()).await?,
    )
    .await;
    Ok(session)
}

/// The starts a machine still owes: its `starting` sessions, oldest first. A start can reach a
/// machine twice (sent at create while it was relinking); the machine ignores a session it has.
pub async fn pending_starts(runner_id: &str) -> laravel::Result<Vec<Down>> {
    let sessions = Session::query()
        .filter(Session::runner_id.eq(runner_id) & Session::state.eq(State::Starting))
        .oldest(Session::created_at)
        .get()
        .await?;
    let mut frames = Vec::with_capacity(sessions.len());
    for session in sessions {
        let repo_url = Project::find(&session.project_id)
            .await?
            .and_then(|project| project.repo_url);
        frames.push(start_frame(&session, repo_url).await?);
    }
    Ok(frames)
}

/// Read fresh at every send, so a resend carries the newest login.
async fn start_frame(session: &Session, repo_url: Option<String>) -> laravel::Result<Down> {
    let login = logins::for_start(&session.agent).await?;
    Ok(Down::SessionStart(Box::new(SessionStart {
        session_id: session.id.clone().into(),
        agent: session.agent.clone(),
        repo_url,
        branch: session.branch.clone(),
        base: session.base.clone(),
        prompt: session.prompt.clone(),
        mode: session.mode.clone(),
        model: session.model.clone(),
        env: Default::default(),
        login,
        github: crate::github::for_start().await?,
        resume: None,
    })))
}

/// Sends the user's next turn. The session counts as working at once, so a second prompt
/// can't slip in before the machine reports back.
pub async fn prompt(
    session: Session,
    text: String,
    attachments: Vec<serde_json::Value>,
) -> laravel::Result<()> {
    check(
        &session,
        Action::Prompt,
        "This session isn't waiting for a prompt.",
    )?;
    check_images(&attachments)?;
    let frame = Down::SessionPrompt {
        session_id: session.id.clone().into(),
        text,
        attachments: (!attachments.is_empty()).then_some(attachments),
    };
    send_moved(session, Input::Machine(&SessionState::Working, None), frame).await
}

/// Images in a prompt: at most four PNG, JPEG, GIF or WebP files of up to 5 MB each.
fn check_images(attachments: &[serde_json::Value]) -> laravel::Result<()> {
    const TYPES: [&str; 4] = ["image/png", "image/jpeg", "image/gif", "image/webp"];
    if attachments.len() > 4 {
        return Err(problem(422, "Send at most four images at a time."));
    }
    for image in attachments {
        let typed = image["type"] == "image"
            && image["mime_type"]
                .as_str()
                .is_some_and(|mime| TYPES.contains(&mime));
        let data = image["data"].as_str().unwrap_or_default();
        if !typed || data.is_empty() {
            return Err(problem(
                422,
                "Only PNG, JPEG, GIF and WebP images can be sent.",
            ));
        }
        // Base64 grows by a third: 5 MB of image is about 6.7 MB of text.
        if data.len() > 7_000_000 {
            return Err(problem(422, "Each image can be at most 5 MB."));
        }
    }
    Ok(())
}

/// Answers the open permission request.
pub async fn answer(session: Session, ask_id: String, option_id: String) -> laravel::Result<()> {
    check(
        &session,
        Action::Answer,
        "This session has no open question.",
    )?;
    let Some(ask) = session_state::pending(&session.pending_ask).filter(|ask| ask.ask_id == ask_id)
    else {
        return Err(problem(409, "That question isn't open any more."));
    };
    // The agent only knows its own options; any other would leave the turn hanging.
    if !ask
        .options
        .iter()
        .any(|option| option.option_id == option_id)
    {
        return Err(problem(422, "Pick one of the question's options."));
    }
    let row = Update::Answer {
        ask_id: ask_id.clone(),
        option_id: option_id.clone(),
    };
    let frame = Down::SessionAnswer {
        session_id: session.id.clone().into(),
        ask_id,
        option_id,
    };
    send_moved(session, Input::Row(&row), frame).await
}

/// Stops the current turn; the machine reports how it ended.
pub async fn cancel(session: Session) -> laravel::Result<()> {
    check(
        &session,
        Action::Cancel,
        "Nothing is running in this session.",
    )?;
    send(
        &session,
        Down::SessionCancel {
            session_id: session.id.clone().into(),
        },
    )
    .await
}

/// Switches the agent's mode.
pub async fn set_mode(mut session: Session, mode: String) -> laravel::Result<()> {
    check(&session, Action::Mode, "This session is over.")?;
    send(
        &session,
        Down::SessionMode {
            session_id: session.id.clone().into(),
            mode: mode.clone(),
        },
    )
    .await?;
    db::transaction(async |_| {
        update!(session { mode: Some(mode) }).await?;
        event_log::append("session.updated", &session.id, session.to_api()).await?;
        Ok(())
    })
    .await
}

/// Changes one of the agent's settings, like its model.
pub async fn set_config(session: Session, id: String, value: String) -> laravel::Result<()> {
    check(&session, Action::Mode, "This session is over.")?;
    send(
        &session,
        Down::SessionConfig {
            session_id: session.id.clone().into(),
            config_id: id,
            value,
        },
    )
    .await
}

/// Renames or archives a session; only what was sent changes.
pub async fn edit(
    session: &mut Session,
    title: Option<String>,
    archived: Option<bool>,
) -> laravel::Result<()> {
    let title = title.unwrap_or_else(|| session.title.clone());
    let archived_at = match archived {
        Some(true) => session.archived_at.or(Some(laravel::now().timestamp())),
        Some(false) => None,
        None => session.archived_at,
    };
    db::transaction(async |_| {
        update!(session { title, archived_at }).await?;
        event_log::append("session.updated", &session.id, session.to_api()).await?;
        Ok(())
    })
    .await
}

/// Deletes an ended session (`gone`), or brings it back. A running one must be ended first.
pub async fn delete(session: &mut Session, gone: bool) -> laravel::Result<()> {
    if gone && !matches!(session.state, State::Ended | State::Failed) {
        return Err(problem(409, "End this AI Session before you delete it."));
    }
    let deleted_at = gone.then(|| laravel::now().timestamp());
    db::transaction(async |_| {
        update!(session { deleted_at }).await?;
        if gone {
            let id = serde_json::json!({ "id": session.id });
            event_log::append("session.deleted", &session.id, id).await?;
        } else {
            event_log::append("session.created", &session.id, session.to_api()).await?;
        }
        Ok(())
    })
    .await
}

/// The session's files from its machine, for `@` mentions: `{files: [...]}`.
pub async fn files(session: &Session) -> laravel::Result<serde_json::Value> {
    check(session, Action::Diff, "The session hasn't started yet.")?;
    let hub = laravel::resolve::<Hub>().await?;
    let session_id = session.id.clone();
    let reply = hub
        .request(&session.runner_id, |req| Down::SessionFiles {
            req,
            session_id: session_id.into(),
        })
        .await
        .map_err(|why| match why {
            NoReply::Offline => problem(503, "That machine isn't connected."),
            NoReply::Timeout => problem(503, "The machine didn't answer in time. Try again."),
        })?;
    match (reply.ok, reply.data) {
        (true, Some(data)) => Ok(data),
        _ => Err(problem(409, "The machine couldn't list the files.")),
    }
}

/// Puts the session's files back as a checkpoint holds them, on its machine.
pub async fn rewind(session: &Session, checkpoint: String) -> laravel::Result<()> {
    check(
        session,
        Action::Rewind,
        "Stop it first: it's working on these files.",
    )?;
    let hub = laravel::resolve::<Hub>().await?;
    let session_id = session.id.clone();
    let reply = hub
        .request(&session.runner_id, |req| Down::SessionRewind {
            req,
            session_id: session_id.into(),
            checkpoint,
        })
        .await
        .map_err(|why| match why {
            NoReply::Offline => problem(503, "That machine isn't connected."),
            NoReply::Timeout => problem(503, "The machine didn't answer in time. Try again."),
        })?;
    if reply.ok {
        Ok(())
    } else {
        tracing::warn!(session = %session.id, error = ?reply.error, "the machine couldn't rewind");
        Err(problem(409, "The machine couldn't put the files back."))
    }
}

/// Takes one hunk back in the session's worktree, on its machine.
pub async fn revert(session: &Session, patch: String) -> laravel::Result<()> {
    check(session, Action::Diff, "The session hasn't started yet.")?;
    let hub = laravel::resolve::<Hub>().await?;
    let session_id = session.id.clone();
    let reply = hub
        .request(&session.runner_id, |req| Down::SessionRevert {
            req,
            session_id: session_id.into(),
            patch,
        })
        .await
        .map_err(|why| match why {
            NoReply::Offline => problem(503, "That machine isn't connected."),
            NoReply::Timeout => problem(503, "The machine didn't answer in time. Try again."),
        })?;
    if reply.ok {
        Ok(())
    } else {
        tracing::warn!(session = %session.id, error = ?reply.error, "the machine couldn't revert a hunk");
        Err(problem(
            409,
            "That change no longer matches the file, so it was left as it is. Check the changes again.",
        ))
    }
}

/// Pushes the session's branch from its machine, then opens a pull request for it on GitHub.
pub async fn open_pr(mut session: Session) -> laravel::Result<Session> {
    check(&session, Action::Diff, "The session hasn't started yet.")?;
    let project = Project::find(&session.project_id)
        .await?
        .ok_or_else(|| problem(409, "This session's project was deleted."))?;
    let url = project
        .repo_url
        .clone()
        .ok_or_else(|| problem(409, "This project has no repo to open a pull request on."))?;
    let hub = laravel::resolve::<Hub>().await?;
    let session_id = session.id.clone();
    let message = session.title.clone();
    let reply = hub
        .request_within(
            &session.runner_id,
            std::time::Duration::from_secs(60),
            |req| Down::SessionPush {
                req,
                session_id: session_id.into(),
                message,
            },
        )
        .await
        .map_err(|why| match why {
            NoReply::Offline => problem(503, "That machine isn't connected."),
            NoReply::Timeout => problem(
                503,
                "The machine didn't finish the push in time. Try again.",
            ),
        })?;
    let branch = match (reply.ok, reply.data) {
        (true, Some(data)) => data["branch"]
            .as_str()
            .unwrap_or(&session.branch)
            .to_owned(),
        _ => {
            let why = reply.error.unwrap_or_default();
            tracing::warn!(session = %session.id, error = %why, "the machine couldn't push");
            return Err(problem(409, "The machine couldn't push the branch."));
        }
    };
    let base = (session.base != "HEAD").then(|| session.base.clone());
    let body = format!(
        "From an AI Session. Its task:\n\n> {}",
        session.prompt.replace('\n', "\n> ")
    );
    let pr = crate::github::open_pr(&url, &branch, base.as_deref(), &session.title, &body).await?;
    db::transaction(async |_| {
        update!(session { pr_url: Some(pr) }).await?;
        event_log::append("session.updated", &session.id, session.to_api()).await?;
        Ok(())
    })
    .await?;
    Ok(session)
}

/// Ends the session at once; the machine hears now, or on its next hello.
pub async fn end(session: Session) -> laravel::Result<()> {
    check(&session, Action::End, "This session already ended.")?;
    let (runner, id) = (session.runner_id.clone(), session.id.clone());
    moved(session, Input::Machine(&SessionState::Ended, None)).await?;
    let hub = laravel::resolve::<Hub>().await?;
    hub.send(
        &runner,
        Down::SessionEnd {
            session_id: id.into(),
        },
    )
    .await;
    Ok(())
}

/// The session's changes against its base, computed by the machine.
pub async fn diff(session: &Session) -> laravel::Result<serde_json::Value> {
    check(session, Action::Diff, "The session hasn't started yet.")?;
    let hub = laravel::resolve::<Hub>().await?;
    let session_id = session.id.clone();
    let reply = hub
        .request(&session.runner_id, |req| Down::SessionDiff {
            req,
            session_id: session_id.into(),
        })
        .await
        .map_err(|why| match why {
            NoReply::Offline => problem(503, "That machine isn't connected."),
            NoReply::Timeout => problem(503, "The machine didn't answer in time. Try again."),
        })?;
    match (reply.ok, reply.data) {
        (true, Some(data)) => Ok(data),
        _ => {
            tracing::warn!(session = %session.id, error = ?reply.error, "the machine couldn't compute a diff");
            Err(problem(409, "The machine couldn't compute the diff."))
        }
    }
}

fn check(session: &Session, action: Action, message: &'static str) -> laravel::Result<()> {
    if session_state::allows(session.state, action) {
        Ok(())
    } else {
        Err(problem(409, message))
    }
}

async fn send(session: &Session, frame: Down) -> laravel::Result<()> {
    let hub = laravel::resolve::<Hub>().await?;
    if hub.send(&session.runner_id, frame).await {
        Ok(())
    } else {
        Err(problem(503, "That machine isn't connected."))
    }
}

/// Moves the session, then sends the frame. In that order: a fast machine's answer is applied
/// after the move, never overwritten by it. If the send fails, the move is undone.
async fn send_moved(mut session: Session, input: Input<'_>, frame: Down) -> laravel::Result<()> {
    let hub = laravel::resolve::<Hub>().await?;
    if !hub.online(&session.runner_id) {
        return Err(problem(503, "That machine isn't connected."));
    }
    let before = Snapshot::of(&session);
    let mut after = before.clone();
    if session_state::apply(&mut after, input) {
        db::transaction(async |_| session_updates::save(&mut session, after).await).await?;
    }
    if hub.send(&session.runner_id, frame).await {
        return Ok(());
    }
    if Snapshot::of(&session) != before {
        db::transaction(async |_| session_updates::save(&mut session, before).await).await?;
    }
    Err(problem(503, "That machine isn't connected."))
}

async fn moved(mut session: Session, input: Input<'_>) -> laravel::Result<()> {
    let mut snapshot = Snapshot::of(&session);
    if session_state::apply(&mut snapshot, input) {
        db::transaction(async |_| session_updates::save(&mut session, snapshot).await).await?;
    }
    Ok(())
}

/// The asked-for machine, else the only one linked now.
async fn pick_runner(hub: &Hub, asked: Option<String>) -> laravel::Result<String> {
    let runners = Device::query()
        .filter(Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null())
        .get()
        .await?;
    if let Some(asked) = asked {
        if runners.iter().any(|runner| runner.id == asked) {
            return Ok(asked);
        }
        return Err(problem(422, "That machine was removed. Pick another one."));
    }
    let mut online = runners.into_iter().filter(|runner| hub.online(&runner.id));
    match (online.next(), online.next()) {
        (Some(runner), None) => Ok(runner.id),
        (None, _) => Err(problem(
            422,
            "No machine is online. Join one, or start one that has joined.",
        )),
        (Some(_), Some(_)) => Err(problem(422, "More than one machine is online. Pick one.")),
    }
}

/// `ainkrad/` and the first six words of the prompt, as a slug.
fn branch_for(prompt: &str) -> String {
    let words: Vec<String> = prompt
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|word| !word.is_empty())
        .take(6)
        .map(str::to_ascii_lowercase)
        .collect();
    let slug = words.join("-");
    let slug = slug.get(..48).unwrap_or(&slug).trim_end_matches('-');
    format!("ainkrad/{}", if slug.is_empty() { "session" } else { slug })
}

/// `branch`, or `branch-2`, `-3`… if a session of the project already has it.
// ponytail: reads every branch of the project; a `LIKE 'branch%'` query if projects get thousands.
/// Every session branch on the project's repo, deleted projects included: projects on one repo
/// share its clone on the machine, where a branch name can only be used once.
async fn branches_on_repo(project: &Project) -> laravel::Result<Vec<String>> {
    let projects: Vec<String> = match &project.repo_url {
        Some(url) => Project::query()
            .filter(Project::repo_url.eq(url.clone()))
            .get()
            .await?
            .into_iter()
            .map(|project| project.id)
            .collect(),
        None => vec![project.id.clone()],
    };
    Ok(Session::query()
        .filter(Session::project_id.is_in(&projects))
        .get()
        .await?
        .into_iter()
        .map(|session| session.branch)
        .collect())
}

/// `branch`, or the first of `branch-2`, `branch-3`… not taken.
fn free_branch(taken: &[String], branch: &str) -> String {
    let mut candidate = branch.to_owned();
    let mut n = 2;
    while taken.contains(&candidate) {
        candidate = format!("{branch}-{n}");
        n += 1;
    }
    candidate
}

/// The prompt's first line, at most 60 characters.
pub fn title_for(prompt: &str) -> String {
    let line = prompt.trim().lines().next().unwrap_or_default().trim();
    match line.char_indices().nth(60) {
        Some((end, _)) => format!("{}…", line[..end].trim_end()),
        None => line.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn branches_and_titles_come_from_the_prompt() {
        assert_eq!(
            branch_for("Fix the login redirect, please now and later"),
            "ainkrad/fix-the-login-redirect-please-now"
        );
        assert_eq!(branch_for("  ¿¡ !!"), "ainkrad/session");
        assert_eq!(branch_for("Ünïcode café fix"), "ainkrad/n-code-caf-fix");
        assert!(branch_for(&"a".repeat(200)).len() <= "ainkrad/".len() + 48);
        assert_eq!(title_for("  Fix the login\nmore detail"), "Fix the login");
        assert_eq!(title_for(&"é".repeat(70)), format!("{}…", "é".repeat(60)));
    }
}
