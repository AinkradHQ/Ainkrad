//! AI sessions: creating one picks its machine, records `session.created`, and sends
//! `session.start` to the machine, now if it is linked, else when it next says hello.

use ainkrad_protocol::api::{self, SessionState, Update};
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, SessionStart};
use laravel::db;
use laravel::model::{create, update};

use crate::event_log;
use crate::http::errors::problem;
use crate::hub::Hub;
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
    // Without one, the agent makes its own branches as it works, named the way the repo names them.
    let branch = new.branch;
    if let Some(name) = &branch
        && branches_on_repo(&new.project).await?.contains(name)
    {
        return Err(problem(
            422,
            "Another session on this repo already uses that branch.",
        ));
    }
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
            branches: laravel::db::Json(
                branch
                    .iter()
                    .map(|name| api::SessionBranch {
                        name: name.clone(),
                        pr_url: None
                    })
                    .collect()
            ),
            branch,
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
        // P3 sends the project's repos; until then a session has the one `repo_url`.
        repos: Vec::new(),
        focus: None,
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

/// The most images one prompt carries.
pub const MAX_IMAGES: usize = 4;
/// The most base64 text one image may be: base64 grows by a third, so 5 MB of image is about
/// 6.7 MB of text.
pub const MAX_IMAGE_BYTES: usize = 7_000_000;
/// The largest prompt body: every image at its largest, plus room for the text and the JSON.
pub const MAX_PROMPT_BODY: usize = MAX_IMAGES * MAX_IMAGE_BYTES + 2_000_000;

/// Images in a prompt: at most [`MAX_IMAGES`] PNG, JPEG, GIF or WebP files of up to 5 MB each.
fn check_images(attachments: &[serde_json::Value]) -> laravel::Result<()> {
    const TYPES: [&str; 4] = ["image/png", "image/jpeg", "image/gif", "image/webp"];
    if attachments.len() > MAX_IMAGES {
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
        if data.len() > MAX_IMAGE_BYTES {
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
    // Restoring a live one would announce it as created a second time.
    if !gone && session.deleted_at.is_none() {
        return Err(problem(409, "This AI Session wasn't deleted."));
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

/// 409 with `message` unless `action` makes sense in the session's state.
pub(crate) fn check(
    session: &Session,
    action: Action,
    message: &'static str,
) -> laravel::Result<()> {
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

/// Every branch of every session on the project's repo, deleted ones included: sessions of
/// projects on one repo share its clone on the machine, so a name can't be used twice.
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
        .flat_map(|session| {
            let made = session.branches.0.into_iter().map(|b| b.name);
            session.branch.into_iter().chain(made)
        })
        .collect())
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
    fn titles_come_from_the_prompt() {
        assert_eq!(title_for("  Fix the login\nmore detail"), "Fix the login");
        assert_eq!(title_for(&"é".repeat(70)), format!("{}…", "é".repeat(60)));
    }
}
