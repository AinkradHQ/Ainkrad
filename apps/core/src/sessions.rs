//! AI sessions: creating one picks its machine, records `session.created`, and sends
//! `session.start` (every repo of the project) to the machine, now if it is linked, else when it
//! next says hello.

use ainkrad_protocol::api;
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{Down, SessionStart, StartRepo};
use laravel::db::{self, Json};
use laravel::model::{create, update};

use crate::decisions::{self, Before, Made, machine, trust};
use crate::event_log;
use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::{
    Ask, Decision, Device, Kind, Level, Project, ProjectRepo, Session, SessionRepo, State,
};
use crate::{logins, project_repos};

/// A session to create, already validated.
pub struct NewSession {
    /// Its repos are read again under its lock.
    pub project: Project,
    pub agent: String,
    pub prompt: String,
    pub runner_id: Option<String>,
    pub branch: Option<String>,
    pub mode: Option<String>,
    pub model: Option<String>,
    /// One of the project's repos, by name.
    pub focus: Option<String>,
    /// Tool kinds answered without asking.
    pub allow: Vec<String>,
    /// Checked with [`branch_prefix_ok`].
    pub branch_prefix: Option<String>,
    /// One of the agent's accounts the person pinned; else its first usable one.
    pub login: Option<crate::models::Login>,
}

/// Creates a session on every repo of its project and sends its start to the machine.
pub async fn create(mut new: NewSession) -> laravel::Result<Session> {
    let hub = laravel::resolve::<Hub>().await?;
    let login_pinned = new.login.is_some();
    // Made first: the decisions about the session are recorded under it, also when it is then
    // refused and never exists.
    let id = String::from(SessionId::generate());
    let (login_id, account_waits) = match new.login.take() {
        Some(pinned) => {
            logins::asked_for(&new.agent, &pinned.id, &id).await;
            (Some(pinned.id), false)
        }
        None => {
            let (account, waits) = logins::first_usable(&new.agent, None, Some(&id)).await?;
            (account.map(|account| account.id), waits)
        }
    };
    let (runner, machine_waits) = pick_runner(
        &hub,
        new.runner_id.clone(),
        &new.agent,
        &new.project.id,
        &id,
    )
    .await?;
    // Logins are Core's: an agent that needs one doesn't start on a machine's own.
    if login_id.is_none()
        && let Some(agent) =
            (runner.to_runner(true).agents.into_iter()).find(|agent| agent.id == new.agent)
        && agent.needs_login
    {
        return Err(logins::none_usable(&agent.id, &agent.name).await?);
    }
    let runner_id = runner.id;
    let session = db::transaction(async |_| {
        // Read under the project's lock, so a repo can't be removed while a session starts on it.
        project_repos::lock(&new.project).await?;
        new.project.load(Project::repos_in_order()).await?;
        let repos = session_repos(&new.project.repos);
        // Without one, the agent makes its own branches as it works, named the way the repo names them.
        let branch = new.branch.clone();
        if let Some(name) = &branch {
            check_branch(&new.project.id, &repos, name).await?;
        }
        let only = repos.first().filter(|_| repos.len() == 1);
        let session = create!(Session {
            id: id.clone(),
            project_id: new.project.id.clone(),
            runner_id: runner_id.clone(),
            agent: new.agent.clone(),
            title: title_for(&new.prompt),
            state: State::Starting,
            mode: new.mode.clone(),
            model: new.model.clone(),
            branches: Json(
                branch
                    .iter()
                    .map(|name| api::SessionBranch {
                        repo: only.map(|repo| repo.name.clone()),
                        name: name.clone(),
                        pr_url: None
                    })
                    .collect()
            ),
            branch,
            base: repos
                .first()
                .map_or_else(|| "HEAD".into(), |repo| repo.base.clone()),
            repos: Json(repos.clone()),
            focus: new.focus.clone(),
            allow: Json(new.allow.clone()),
            branch_prefix: new.branch_prefix.clone(),
            login_id: login_id.clone(),
            login_pinned,
            prompt: new.prompt.clone(),
        })
        .await?;
        event_log::append("session.created", &session.id, session.to_api()).await?;
        Ok(session)
    })
    .await?;
    // Put to the person: it stays `starting` until they answer ([`decided`]).
    if !(account_waits || machine_waits) {
        // Offline: it stays `starting` and goes out on the machine's next hello.
        hub.send(&session.runner_id, start_frame(&session).await?)
            .await;
    }
    Ok(session)
}

/// The person answered `decision`: its session gets the machine or account they chose, and
/// starts once nothing about it is left to answer.
pub async fn decided(decision: &Decision) -> laravel::Result<()> {
    let (Some(subject), Some(chosen)) = (&decision.subject, decision.chosen.clone()) else {
        return Ok(());
    };
    if !decision.asked.is_some_and(Ask::holds) {
        return Ok(());
    }
    // Deleted meanwhile: its open decisions were closed, so this is one answered just before.
    let Some(mut session) = (Session::query().filter(Session::id.eq(subject)).first()).await?
    else {
        return Ok(());
    };
    if session.state != State::Starting {
        return Ok(());
    }
    db::transaction(async |_| {
        if decision.kind == machine::KIND.id {
            update!(session { runner_id: chosen }).await?;
        } else {
            update!(session {
                login_id: Some(chosen)
            })
            .await?;
        }
        event_log::append("session.updated", &session.id, session.to_api()).await
    })
    .await?;
    if !decisions::waiting().await?.contains(&session.id) {
        let hub = laravel::resolve::<Hub>().await?;
        hub.send(&session.runner_id, start_frame(&session).await?)
            .await;
    }
    Ok(())
}

/// The project's repos as a session starts on them.
fn session_repos(repos: &[ProjectRepo]) -> Vec<SessionRepo> {
    repos
        .iter()
        .map(|repo| SessionRepo {
            name: repo.name.clone(),
            url: repo.repo_url.clone(),
            // `HEAD` is the repo's default branch, for a repo that names none.
            base: repo.default_branch.clone().unwrap_or_else(|| "HEAD".into()),
            current: None,
        })
        .collect()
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

/// The starts a machine still owes: its `starting` sessions, oldest first, less those that wait
/// for the person's answer. A start can reach a machine twice (sent at create while it was
/// relinking); the machine ignores a session it has.
pub async fn pending_starts(runner_id: &str) -> laravel::Result<Vec<Down>> {
    let waiting = decisions::waiting().await?;
    let sessions = Session::query()
        .filter(Session::runner_id.eq(runner_id) & Session::state.eq(State::Starting))
        .oldest(Session::created_at)
        .get()
        .await?;
    let mut frames = Vec::with_capacity(sessions.len());
    for session in sessions {
        if !waiting.contains(&session.id) {
            frames.push(start_frame(&session).await?);
        }
    }
    Ok(frames)
}

/// Read fresh at every send, so a resend carries the newest login.
async fn start_frame(session: &Session) -> laravel::Result<Down> {
    let login = start_login(session).await?;
    // Each repo's owner, the first repo's first: repos of different owners each get a token.
    let owners: Vec<String> = (session.repos.0.iter())
        .filter_map(|repo| crate::github::github_repo(&repo.url))
        .map(|(owner, _)| owner)
        .collect();
    let repos = &session.repos.0;
    Ok(Down::SessionStart(Box::new(SessionStart {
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
            })
            .collect(),
        focus: session.focus.clone(),
        branch: session.branch.clone(),
        base: session.base.clone(),
        prompt: session.prompt.clone(),
        mode: session.mode.clone(),
        model: session.model.clone(),
        env: Default::default(),
        login,
        github: crate::github::connections::for_owners(&owners).await?,
        resume: None,
        branch_prefix: session.branch_prefix.clone(),
        notes: crate::lore::settings::get().await?.ai_access,
    })))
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

/// The machine `session` runs on, decided by [`machine`] and recorded, and whether the choice
/// waits for the person's answer. Core's own server is a machine like any other.
async fn pick_runner(
    hub: &Hub,
    asked: Option<String>,
    agent: &str,
    project: &str,
    session: &str,
) -> laravel::Result<(Device, bool)> {
    let (facts, runners) = machine::facts(hub, asked.clone(), agent, project).await?;
    let (decider, ranking) = machine::decide(&facts);
    let level = trust::level(&machine::KIND).await;
    let before = match level {
        Level::Watch => Some(pick_runner_before(hub, asked, agent, project).await),
        Level::Suggest | Level::Act => None,
    };
    let waits = decisions::record(Made {
        kind: &machine::KIND,
        subject: Some(session),
        level,
        decider,
        pick: machine::pick(&facts),
        can_wait: true,
        facts: &facts,
        ranking: &ranking,
        before: (before.as_ref())
            .map(|picked| Before::of(picked.as_ref().map(|runner| Some(runner.id.as_str())))),
    })
    .await;
    let runner = match before {
        Some(picked) => picked,
        None => (runners
            .into_iter()
            .find(|runner| Some(&runner.id) == ranking.chosen.as_ref()))
        .ok_or_else(|| problem(422, ranking.blocked.unwrap_or_default())),
    }?;
    Ok((runner, waits))
}

/// The pick as it was before decisions: what the kind is compared with while it is in shadow.
async fn pick_runner_before(
    hub: &Hub,
    asked: Option<String>,
    agent: &str,
    project: &str,
) -> laravel::Result<Device> {
    let runners = Device::query()
        .filter(Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null())
        .get()
        .await?;
    if let Some(asked) = asked {
        if let Some(runner) = runners.into_iter().find(|runner| runner.id == asked) {
            return Ok(runner);
        }
        return Err(problem(422, "That machine was removed. Pick another one."));
    }
    let online: Vec<Device> = runners
        .into_iter()
        .filter(|runner| hub.online(&runner.id))
        .collect();
    if online.is_empty() {
        return Err(problem(
            422,
            "No machine is online. Join one, or start one that has joined.",
        ));
    }
    let has_agent = |runner: &Device| {
        runner
            .to_runner(true)
            .agents
            .iter()
            .any(|info| info.id == agent && info.ready)
    };
    let with_agent: Vec<Device> = online.into_iter().filter(has_agent).collect();
    if with_agent.is_empty() {
        return Err(problem(
            422,
            format!("No online machine has {agent} ready. Install it on one in Machines."),
        ));
    }
    let mut fit: Vec<Device> = with_agent
        .into_iter()
        // Outdated, or waiting for a quiet moment to update: a new AI Session would keep it waiting.
        .filter(|runner| !runner.outdated() && !runner.waits_to_update())
        .collect();
    if fit.is_empty() {
        return Err(problem(
            422,
            format!("Every machine with {agent} needs an update first. Update one in Machines."),
        ));
    }
    let ids: Vec<String> = fit.iter().map(|runner| runner.id.clone()).collect();
    let busy = Session::query()
        .filter(Session::runner_id.is_in(&ids) & Session::state.is_in(State::BUSY))
        .get()
        .await?;
    let ran: Vec<String> = db::table("sessions")
        .filter(db::col("runner_id").is_in(&ids) & db::col("project_id").eq(project))
        .pluck("runner_id")
        .await?;
    let free = |runner: &Device| {
        let held = busy.iter().filter(|s| s.runner_id == runner.id).count();
        i64::from(runner.slots.unwrap_or(1)) - i64::try_from(held).unwrap_or(i64::MAX)
    };
    let knows = |runner: &Device| ran.contains(&runner.id);
    fit.sort_by(|a, b| {
        (free(b), knows(b))
            .cmp(&(free(a), knows(a)))
            .then_with(|| a.name.cmp(&b.name))
    });
    Ok(fit.swap_remove(0))
}

/// Whether git accepts a branch name that starts with `prefix` (`git check-ref-format --branch`):
/// no spaces, controls, `~^:?*[\`, backticks (they would reach the agent's instructions), `..`,
/// `@{` or `//`, no part starting with `.` or ending with `.lock`, and not starting with `-` or
/// `/`.
pub fn branch_prefix_ok(prefix: &str) -> bool {
    let name = format!("{prefix}x");
    !name.starts_with(['-', '/'])
        && !name
            .chars()
            .any(|c| c.is_ascii_control() || " ~^:?*[\\`".contains(c))
        && !["..", "@{", "//", ".lock/"]
            .iter()
            .any(|bad| name.contains(bad))
        && !name.split('/').any(|part| part.starts_with('.'))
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

    #[test]
    fn a_branch_prefix_must_start_a_name_git_accepts() {
        for good in ["ahmed/", "ai-", "team/ahmed/", "x.y_z/"] {
            assert!(branch_prefix_ok(good), "{good}");
        }
        for bad in [
            "-x", "/x", "a b/", "a..b", "a//", ".hidden/", "a/.b", "x.lock/", "a~", "a:b", "a@{",
            "a`b", "a\\b",
        ] {
            assert!(!branch_prefix_ok(bad), "{bad}");
        }
    }
}
