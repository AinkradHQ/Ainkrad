//! AI sessions: creating one picks its machine, records `session.created`, and sends
//! `session.start` (every repo of the project) to the machine, now if it is linked, else when it
//! next says hello.

use ainkrad_protocol::api;
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, SessionStart, StartRepo};
use laravel::db::{self, Json};
use laravel::model::{create, update};

use crate::decisions::{self, session_model};
use crate::event_log;
use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::{Project, ProjectRepo, Session, SessionRepo, State};
use crate::{logins, project_branches, project_repos, session_attachments, session_decisions};

/// A session to create, already validated.
pub struct NewSession {
    /// Its repos are read again under its lock.
    pub project: Project,
    pub agent: String,
    pub prompt: String,
    /// The images and files sent with it, already checked (`session_attachments::check`).
    pub attachments: Vec<serde_json::Value>,
    /// The pasted parts of `prompt`, as the app marked them, and whether it saw the rest typed
    /// (`brain::prompts::keep`).
    pub pasted: Option<Vec<Vec<u64>>>,
    pub typed: bool,
    pub runner_id: Option<String>,
    pub branch: Option<String>,
    pub mode: Option<String>,
    pub model: Option<String>,
    /// One of the project's repos, by name.
    pub focus: Option<String>,
    /// A branch of origin in that repo to go on with, instead of starting from its base.
    pub start: Option<String>,
    /// Tool kinds answered without asking.
    pub allow: Vec<String>,
    /// Checked with [`crate::branch_names::prefix_ok`].
    pub branch_prefix: Option<String>,
    /// One of the agent's accounts the person pinned; else its first usable one.
    pub login: Option<crate::models::Login>,
}

/// Creates a session on every repo of its project and sends its start to the machine.
pub async fn create(new: NewSession) -> laravel::Result<Session> {
    // Made first: the decisions about the session are recorded under it, also when it is then
    // refused and never exists.
    let id = String::from(SessionId::generate());
    let created = place(new, &id).await;
    // Refused: nobody is asked about a session that never existed.
    if created.is_err()
        && let Err(error) = decisions::close(&id).await
    {
        tracing::error!(%error, "couldn't close the decisions of a refused session");
    }
    created
}

async fn place(mut new: NewSession, id: &str) -> laravel::Result<Session> {
    let hub = laravel::resolve::<Hub>().await?;
    let login_pinned = new.login.is_some();
    let (login_id, account_waits) = match new.login.take() {
        Some(pinned) => {
            decisions::account::asked_for(&new.agent, &pinned.id, id).await;
            (Some(pinned.id), false)
        }
        None => {
            let (account, waits) = logins::first_usable(&new.agent, None, Some(id)).await?;
            (account.map(|account| account.id), waits)
        }
    };
    let (runner, machine_waits) = session_decisions::pick_runner(
        &hub,
        new.runner_id.clone(),
        &new.agent,
        &new.project.id,
        id,
    )
    .await?;
    let agent = (runner.to_runner(true).agents.into_iter()).find(|agent| agent.id == new.agent);
    // Logins are Core's: an agent that needs one doesn't start on a machine's own.
    if login_id.is_none()
        && let Some(agent) = agent.as_ref().filter(|agent| agent.needs_login)
    {
        return Err(logins::none_usable(&agent.id, &agent.name).await?);
    }
    let offered = agent.map(|agent| agent.models).unwrap_or_default();
    let model_pinned = new.model.is_some();
    let (model, model_waits) = match new.model.take() {
        Some(asked) => {
            session_model::asked_for(&new.agent, &offered, &new.prompt, &asked, id).await;
            (Some(asked), false)
        }
        None => session_model::pick(&new.agent, &offered, &new.prompt, id).await?,
    };
    let runner_id = runner.id;
    let session = db::transaction(async |_| {
        // Read under the project's lock, so a repo can't be removed while a session starts on it.
        project_repos::lock(&new.project).await?;
        new.project.load(Project::repos_in_order()).await?;
        let mut repos = session_repos(&new.project);
        // The project's own prefix, else the one the app sent (its Settings → Projects).
        let branch_prefix =
            (new.project.prefix_or(new.branch_prefix.as_deref())).map(str::to_owned);
        // Without one, the agent makes its own branches as it works, named the way the repo names them.
        let mut branch = new.branch.clone();
        if let Some(name) = &branch {
            check_branch(&new.project.id, &repos, name).await?;
        }
        let on = go_on_with(&new, &mut repos).await?;
        let only = repos.first().filter(|_| repos.len() == 1);
        // A single repo's checked-out branch is the session's own.
        if let (Some(on), Some(_)) = (&on, only) {
            branch = Some(on.name.clone());
        }
        let session = create!(Session {
            id: id.to_owned(),
            project_id: new.project.id.clone(),
            runner_id: runner_id.clone(),
            agent: new.agent.clone(),
            title: title_for(&new.prompt),
            state: State::Starting,
            mode: new.mode.clone(),
            model: model.clone(),
            branches: Json(match on {
                Some(on) => vec![on],
                None => branch
                    .iter()
                    .map(|name| api::SessionBranch {
                        repo: only.map(|repo| repo.name.clone()),
                        name: name.clone(),
                        pr_url: None,
                        base: None,
                        checks: None,
                    })
                    .collect(),
            }),
            branch,
            base: repos
                .first()
                .map_or_else(|| "HEAD".into(), |repo| repo.base.clone()),
            repos: Json(repos.clone()),
            focus: new.focus.clone(),
            allow: Json(new.allow.clone()),
            branch_prefix,
            login_id: login_id.clone(),
            login_pinned,
            model_pinned,
            prompt: new.prompt.clone(),
        })
        .await?;
        session_attachments::keep(&session.id, &new.attachments).await?;
        event_log::append("session.created", &session.id, session.to_api()).await?;
        Ok(session)
    })
    .await?;
    // Before its start goes out: the machine reports the prompt back, and Core must know it then.
    crate::brain::prompts::keep(
        &session.id,
        &session.prompt,
        new.pasted.as_deref(),
        new.typed,
    )
    .await;
    // Put to the person: it stays `starting` until they answer ([`decided`]).
    if !(account_waits || machine_waits || model_waits) {
        start(&hub, &session).await?;
    }
    Ok(session)
}

/// Sends `session`'s start to its machine. Offline: it stays `starting` and goes out on the
/// machine's next hello.
pub async fn start(hub: &Hub, session: &Session) -> laravel::Result<()> {
    if let Some(told) = send_start(hub, session).await? {
        crate::brain::brief::given(&session.id, &told).await;
    }
    Ok(())
}

/// Builds and sends `session`'s start; the memories it told, `None` when it was no longer owed.
async fn send_start(hub: &Hub, session: &Session) -> laravel::Result<Option<Vec<String>>> {
    // Boxed: building a start is a large future, which every caller up to the route would hold on
    // its stack once more.
    let (mut frame, told) = Box::pin(start_frame(session)).await?;
    // Building it waits on GitHub: the person may have ended or deleted the session meanwhile,
    // and the machine has had that news already.
    let owed = (Session::find(&session.id).await?)
        .filter(|now| now.deleted_at.is_none() && now.state == State::Starting);
    let Some(now) = owed else {
        return Ok(None);
    };
    // Changed meanwhile, and the machine, without the session yet, dropped that news.
    if let Down::SessionStart(start) = &mut frame {
        (start.mode, start.model) = (now.mode, now.model);
    }
    hub.send(&now.runner_id, frame).await;
    Ok(Some(told))
}

/// The project's repos as a session starts on them.
fn session_repos(project: &Project) -> Vec<SessionRepo> {
    (project.repos.iter())
        .map(|repo| SessionRepo {
            name: repo.name.clone(),
            url: repo.repo_url.clone(),
            // `HEAD` is the repo's default branch, for a repo that names none.
            base: (repo.starts_from(project.base_branch.as_deref()))
                .map_or_else(|| "HEAD".into(), str::to_owned),
            current: None,
            start: None,
        })
        .collect()
}

/// Points the repo the work is about at the branch of origin the session is to go on with
/// (`NewSession::start`) and gives that branch as the session's own; `None` when it starts as
/// most do, from the repo's base. That is also how it starts while a live session is on the
/// branch: two agents on one branch commit under each other's feet, and a review of a pull
/// request whose session still waits must start all the same.
async fn go_on_with(
    new: &NewSession,
    repos: &mut [SessionRepo],
) -> laravel::Result<Option<api::SessionBranch>> {
    let (Some(focus), Some(branch), None) = (&new.focus, &new.start, &new.branch) else {
        return Ok(None);
    };
    let Some(repo) = repos.iter_mut().find(|repo| &repo.name == focus) else {
        return Ok(None);
    };
    if &repo.base == branch {
        return Ok(None);
    }
    let live = project_branches::all_live_sessions().await?;
    if project_branches::used_in(&live, &repo.url).contains(branch) {
        return Ok(None);
    }
    repo.start = Some(branch.clone());
    repo.current = Some(branch.clone());
    Ok(Some(api::SessionBranch {
        repo: Some(repo.name.clone()),
        name: branch.clone(),
        pr_url: None,
        base: None,
        checks: None,
    }))
}

/// 422 unless a session may start on the branch `name`: only on a single repo, and never one
/// another session on that repo uses.
async fn check_branch(project_id: &str, repos: &[SessionRepo], name: &str) -> laravel::Result<()> {
    if repos.len() > 1 {
        return Err(problem(
            422,
            "A session across repos makes its own branches. Leave out the branch.",
        ));
    }
    if branches_on_repo(project_id, repos.first())
        .await?
        .iter()
        .any(|used| used == name)
    {
        return Err(problem(
            422,
            "Another session on this repo already uses that branch.",
        ));
    }
    Ok(())
}

/// Sends the starts a machine is still owed: its `starting` sessions, oldest first, less those
/// that wait for the person's answer. A start can reach a machine twice (sent at create while it was
/// relinking); the machine ignores a session it has.
pub async fn send_pending_starts(runner_id: &str) -> laravel::Result<()> {
    let hub = laravel::resolve::<Hub>().await?;
    let waiting = decisions::waiting().await?;
    let sessions = Session::query()
        .filter(Session::runner_id.eq(runner_id) & Session::state.eq(State::Starting))
        .oldest(Session::created_at)
        .get()
        .await?;
    for session in sessions {
        if !waiting.contains(&session.id) {
            send_start(&hub, &session).await?;
        }
    }
    Ok(())
}

/// Read fresh at every send, so a resend carries the newest login. With the memories the start
/// tells the agent, for `brief::given`.
async fn start_frame(session: &Session) -> laravel::Result<(Down, Vec<String>)> {
    let login = start_login(session).await?;
    let (brief, told) = crate::brain::brief::told(&session.project_id).await;
    // Each repo's owner, the first repo's first: repos of different owners each get a token.
    let owners: Vec<String> = (session.repos.0.iter())
        .filter_map(|repo| crate::github::github_repo(&repo.url))
        .map(|(owner, _)| owner)
        .collect();
    let repos = &session.repos.0;
    let start = Down::SessionStart(Box::new(SessionStart {
        session_id: session.id.clone().into(),
        agent: session.agent.clone(),
        // For a machine from before repos, which reads only this.
        repo_url: repos.first().map(|repo| repo.url.clone()),
        repos: repos
            .iter()
            .map(|repo| StartRepo {
                name: repo.name.clone(),
                url: repo.url.clone(),
                base: Some(repo.base.clone()),
                start: repo.start.clone(),
            })
            .collect(),
        focus: session.focus.clone(),
        // A branch to go on with is the repo's `start`. As `branch` a machine from before it
        // would cut a new branch of that name from the base; without it, it starts detached.
        branch: (session.branch.clone()).filter(|_| repos.iter().all(|repo| repo.start.is_none())),
        base: session.base.clone(),
        prompt: session.prompt.clone(),
        attachments: session_attachments::kept(&session.id).await?,
        mode: session.mode.clone(),
        model: session.model.clone(),
        env: Default::default(),
        login,
        github: crate::github::for_session_start(session, &owners).await?,
        resume: None,
        branch_prefix: session.branch_prefix.clone(),
        notes: crate::lore::settings::get().await?.ai_access,
        brief,
    }));
    Ok((start, told))
}

/// The account a start carries: the session's own, else (one from before accounts, or one whose
/// account was deleted) the agent's first usable one. A start can go out many times, so this
/// choice isn't recorded again.
async fn start_login(session: &Session) -> laravel::Result<Option<ainkrad_protocol::link::Login>> {
    let own = match &session.login_id {
        Some(id) => logins::readable(id).await,
        None => None,
    };
    let account = match own {
        Some(account) => Some(account),
        None => logins::first_usable(&session.agent, None, None).await?.0,
    };
    Ok(account.as_ref().map(logins::for_start))
}

/// Gives sessions from before repos their project's first repo, and tags their branches with
/// it. Sessions that have repos are left alone, so it runs once per session.
pub async fn backfill_repos() -> laravel::Result<()> {
    db::query!(
        "UPDATE sessions s SET \
         repos = jsonb_build_array(jsonb_build_object('name', r.name, 'url', r.repo_url, 'base', s.base)), \
         branches = COALESCE((SELECT jsonb_agg(b.item || jsonb_build_object('repo', r.name) ORDER BY b.n) \
           FROM jsonb_array_elements(s.branches) WITH ORDINALITY AS b(item, n)), '[]'::jsonb) \
         FROM project_repos r \
         WHERE r.project_id = s.project_id AND r.position = 0 AND s.repos = '[]'::jsonb"
    )
    .statement()
    .await?;
    Ok(())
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
    let was = session.title.clone();
    db::transaction(async |_| {
        update!(session { title, archived_at }).await?;
        crate::terminals::follow_session(&session.id, &was, &session.title).await?;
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
            decisions::close(&session.id).await?;
            let id = serde_json::json!({ "id": session.id });
            event_log::append("session.deleted", &session.id, id).await?;
        } else {
            event_log::append("session.created", &session.id, session.to_api()).await?;
        }
        Ok(())
    })
    .await
}

/// Every branch any session made in `repo` (the project's own sessions, for a project with
/// none), deleted sessions included: sessions on one repo share its clone on the machine, so a
/// name can't be used twice.
async fn branches_on_repo(
    project_id: &str,
    repo: Option<&SessionRepo>,
) -> laravel::Result<Vec<String>> {
    let projects: Vec<String> = match repo {
        Some(repo) => ProjectRepo::query()
            .filter(ProjectRepo::repo_url.eq(repo.url.clone()))
            .get()
            .await?
            .into_iter()
            .map(|repo| repo.project_id)
            .collect(),
        None => vec![project_id.to_owned()],
    };
    let url = repo.map(|repo| &repo.url);
    let mut names = Vec::new();
    for session in Session::query()
        .filter(Session::project_id.is_in(&projects))
        .get()
        .await?
    {
        let url_of = |name: Option<&String>| {
            let mut repos = session.repos.0.iter();
            repos
                .find(|repo| Some(&repo.name) == name)
                .map(|repo| &repo.url)
        };
        let made = session.branches.0.iter();
        names.extend(
            made.filter(|b| url_of(b.repo.as_ref()) == url)
                .map(|b| b.name.clone()),
        );
        if !session.across_repos() && session.repos.0.first().map(|repo| &repo.url) == url {
            names.extend(session.branch.clone());
        }
    }
    Ok(names)
}

/// The prompt's first line, at most 60 characters.
pub fn title_for(prompt: &str) -> String {
    first_line(prompt, 60)
}

/// `text`'s first line, cut to `most` characters and an ellipsis when it is longer.
pub fn first_line(text: &str, most: usize) -> String {
    let line = text.trim().lines().next().unwrap_or_default().trim();
    match line.char_indices().nth(most) {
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
