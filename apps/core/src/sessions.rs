//! AI sessions: creating one picks its machine and branch, records `session.created`, and sends
//! `session.start` to the machine, now if it is linked, else when it next says hello.

use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, SessionStart};
use laravel::db;
use laravel::model::create;

use crate::event_log;
use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::{Device, Kind, Project, Session, State};

/// A session to create, already validated.
pub struct NewSession {
    pub project: Project,
    pub agent: String,
    pub prompt: String,
    pub runner_id: Option<String>,
    pub branch: Option<String>,
    pub mode: Option<String>,
}

/// Creates a session and sends its start to the machine.
pub async fn create(new: NewSession) -> laravel::Result<Session> {
    let hub = laravel::resolve::<Hub>().await?;
    let runner_id = pick_runner(&hub, new.runner_id.or(new.project.runner_id.clone())).await?;
    let branch = match new.branch {
        Some(branch) => branch,
        None => free_branch(&new.project.id, &branch_for(&new.prompt)).await?,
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
        start_frame(&session, new.project.repo_url.clone()),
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
        frames.push(start_frame(&session, repo_url));
    }
    Ok(frames)
}

fn start_frame(session: &Session, repo_url: Option<String>) -> Down {
    Down::SessionStart(Box::new(SessionStart {
        session_id: session.id.clone().into(),
        agent: session.agent.clone(),
        repo_url,
        branch: session.branch.clone(),
        base: session.base.clone(),
        prompt: session.prompt.clone(),
        mode: session.mode.clone(),
        env: Default::default(),
        // Logins arrive with E2-9 and GitHub with E2-10.
        login: None,
        github: None,
        resume: None,
    }))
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
async fn free_branch(project_id: &str, branch: &str) -> laravel::Result<String> {
    let taken: Vec<String> = Session::query()
        .filter(Session::project_id.eq(project_id))
        .get()
        .await?
        .into_iter()
        .map(|session| session.branch)
        .collect();
    let mut candidate = branch.to_owned();
    let mut n = 2;
    while taken.contains(&candidate) {
        candidate = format!("{branch}-{n}");
        n += 1;
    }
    Ok(candidate)
}

/// The prompt's first line, at most 60 characters.
fn title_for(prompt: &str) -> String {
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
