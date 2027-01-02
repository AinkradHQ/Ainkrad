//! The decisions about a session: which machine it gets, and the person's answers to the ones
//! that hold its start.

use laravel::db;
use laravel::model::update;

use crate::decisions::{self, Before, Made, machine, permission, session_model, trust};
use crate::event_log;
use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::{Ask, Decision, Device, Kind, Level, Session, State};
use crate::sessions;

/// Records the person's answer to the decision `id`. The session it held gets the machine or
/// account they chose, and starts once nothing about it is left to answer.
pub async fn answer(id: &str, chosen: &str) -> laravel::Result<Decision> {
    // Read before the lock: the session is locked first, then its decision, the order ending a
    // session takes them in.
    let before = Decision::query()
        .filter(Decision::id.eq(id))
        .first()
        .await?;
    let subject = (before.as_ref()).and_then(|decision| decision.subject.clone());
    let request = before.is_some_and(|before| before.kind == permission::KIND.id);
    let (decision, ready) = db::transaction(async |_| {
        let session = match &subject {
            Some(subject) => {
                (Session::query().filter(Session::id.eq(subject)))
                    .lock_for_update()
                    .first()
                    .await?
            }
            None => None,
        };
        // With the session held, and read again: its request can't be answered, dropped or put
        // back to the person in between.
        let request = match request {
            true => {
                Decision::query()
                    .filter(Decision::id.eq(id))
                    .first()
                    .await?
            }
            false => None,
        };
        if let Some(request) = &request {
            permission::sendable(request, chosen).await?;
        }
        let decision = decisions::answer(id, chosen).await?;
        let ready = match session {
            Some(session) => decided(&decision, session).await?,
            None => None,
        };
        Ok((decision, ready))
    })
    .await?;
    if let Some(session) = ready {
        let sent = match laravel::resolve::<Hub>().await {
            Ok(hub) => sessions::start(&hub, &session).await,
            Err(error) => Err(error),
        };
        // The answer stands: the start goes out on the machine's next hello.
        if let Err(error) = sent {
            tracing::error!(session = session.id, %error, "couldn't start a session after its answer");
        }
    }
    if decision.kind == permission::KIND.id {
        permission::confirmed(&decision).await;
    }
    decisions::checked(&decision).await;
    Ok(decision)
}

/// Gives `session` what the person chose in `decision`. The session, when nothing about it
/// waits any more and it can start. Called with the session's row locked.
async fn decided(decision: &Decision, mut session: Session) -> laravel::Result<Option<Session>> {
    let Some(chosen) = decision.chosen.clone() else {
        return Ok(None);
    };
    // A spot check changes nothing, and a session that ended meanwhile takes nothing.
    if !decision.asked.is_some_and(Ask::holds) || session.state != State::Starting {
        return Ok(None);
    }
    if decision.kind == machine::KIND.id {
        update!(session { runner_id: chosen }).await?;
    } else if decision.kind == session_model::KIND.id {
        // Their answer, even one that agrees with the pick: the model is theirs now.
        update!(session {
            model: Some(chosen),
            model_pinned: true,
        })
        .await?;
    } else {
        update!(session {
            login_id: Some(chosen)
        })
        .await?;
    }
    event_log::append("session.updated", &session.id, session.to_api()).await?;
    let waits = decisions::waiting().await?.contains(&session.id);
    Ok((!waits).then_some(session))
}

/// The machine `session` runs on, decided by [`machine`] and recorded, and whether the choice
/// waits for the person's answer. Core's own server is a machine like any other.
pub(crate) async fn pick_runner(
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
    let overrode = machine::overrode(&facts);
    let waits = decisions::record(Made {
        kind: &machine::KIND,
        subject: Some(session),
        level,
        decider,
        pick: machine::pick(&facts),
        check: overrode.then_some(false),
        can_wait: true,
        facts: &facts,
        ranking: &ranking,
        before: (before.as_ref())
            .map(|picked| Before::of(picked.as_ref().map(|runner| Some(runner.id.as_str())))),
    })
    .await;
    if overrode && let Err(error) = trust::review(&machine::KIND).await {
        tracing::error!(%error, "couldn't review the machine kind after the person's own choice");
    }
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
/// It is also what happens while the kind only watches, so it knows the project's tools too.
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
    let ran = machine::ran(&ids, project).await?;
    let free = |runner: &Device| {
        let held = busy.iter().filter(|s| s.runner_id == runner.id).count();
        i64::from(runner.slots.unwrap_or(1)) - i64::try_from(held).unwrap_or(i64::MAX)
    };
    let knows = |runner: &Device| ran.contains(&runner.id);
    let needs = machine::needs(project).await?;
    let equipped = |runner: &Device| machine::lacks(runner, &needs).is_empty();
    let has_memory = |runner: &Device| runner.low_memory != Some(true);
    fit.sort_by(|a, b| {
        (equipped(b), has_memory(b), free(b), knows(b))
            .cmp(&(equipped(a), has_memory(a), free(a), knows(a)))
            .then_with(|| a.name.cmp(&b.name))
    });
    Ok(fit.swap_remove(0))
}
