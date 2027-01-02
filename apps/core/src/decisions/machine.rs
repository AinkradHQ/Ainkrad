//! Which machine an AI Session runs on: the one the person asked for, else among the online
//! machines with the agent ready and no update waiting, one that has every tool the project
//! needs, then one that isn't short of memory, then the one with the most free slots, then one
//! that ran the project before (its repos are there already).

use ainkrad_decide::{Candidate, Choice, Ranking, Rules};
use laravel::db;
use serde::{Deserialize, Serialize};

use super::Kind;
use crate::hub::Hub;
use crate::models::{Device, Kind as DeviceKind, Level, Project, Session, State};

/// The kind.
pub const KIND: Kind = Kind {
    id: "session.machine",
    title: "Which machine an AI Session runs on",
    rules: 2,
    first: Level::Watch,
    shown: false,
    asks: None,
    again: |facts| Some(decide(&serde_json::from_value(facts.clone()).ok()?).1),
};

/// What the decision is given.
#[derive(Debug, Serialize, Deserialize)]
pub struct Facts {
    /// The agent the session runs.
    pub agent: String,
    /// The machine the person asked for.
    pub asked: Option<String>,
    /// Every machine that hasn't been removed.
    pub machines: Vec<Machine>,
}

/// One machine as the decision sees it.
#[derive(Debug, Serialize, Deserialize)]
pub struct Machine {
    pub id: String,
    pub name: String,
    pub online: bool,
    /// The session's agent is installed and ready on it.
    pub agent_ready: bool,
    /// Outdated, or waiting for a quiet moment to update: a new session would keep it waiting.
    pub needs_update: bool,
    /// It is short of memory right now; facts stored before Core knew say it isn't.
    #[serde(default)]
    pub low_memory: bool,
    /// The tools the project needs that it didn't find; none for a machine from before it
    /// reported its tools, and in facts stored before Core knew.
    #[serde(default)]
    pub lacks: Vec<String>,
    /// Its slots less the sessions busy on it.
    pub free_slots: i64,
    /// A session of the project ran on it.
    pub ran_project: bool,
}

impl Choice for Machine {
    fn id(&self) -> &str {
        &self.id
    }
    fn label(&self) -> &str {
        &self.name
    }
}

/// What the rules pick, whatever the person asked for.
pub fn pick(facts: &Facts) -> Option<String> {
    rules(&facts.agent).rank(&facts.machines).chosen
}

/// Decides, and says who did: `human` when the person asked for a machine, else `rules`.
pub fn decide(facts: &Facts) -> (&'static str, Ranking) {
    let Some(asked) = &facts.asked else {
        return ("rules", rules(&facts.agent).rank(&facts.machines));
    };
    let candidates: Vec<Candidate> = (facts.machines.iter())
        .map(|machine| Candidate {
            id: machine.id.clone(),
            label: machine.name.clone(),
            rejected: None,
            scores: vec![],
        })
        .collect();
    let chosen = candidates
        .iter()
        .any(|machine| &machine.id == asked)
        .then(|| asked.clone());
    let blocked = chosen
        .is_none()
        .then(|| "That machine was removed. Pick another one.".to_owned());
    (
        "human",
        Ranking {
            chosen,
            blocked,
            candidates,
        },
    )
}

fn rules(agent: &str) -> Rules<Machine> {
    let not_ready = format!("{agent} isn't ready on it");
    Rules::new()
        .filter(
            "No machine is online. Join one, or start one that has joined.",
            |machine: &Machine| (!machine.online).then(|| "It is offline".to_owned()),
        )
        .filter(
            format!("No online machine has {agent} ready. Install it on one in Machines."),
            move |machine| (!machine.agent_ready).then(|| not_ready.clone()),
        )
        .filter(
            format!("Every machine with {agent} needs an update first. Update one in Machines."),
            |machine| {
                machine
                    .needs_update
                    .then(|| "It needs an update first".to_owned())
            },
        )
        // A machine without a tool the project needs is picked only when none has them all: a Go
        // test run went to a machine with no Go (2027-01-01 walk).
        .score("has_tools", |machine| i64::from(machine.lacks.is_empty()))
        // Load before slots: a laptop deep in swap with two free slots is the worse choice.
        .score("has_memory", |machine| i64::from(!machine.low_memory))
        .score("free_slots", |machine| machine.free_slots)
        .score("ran_project", |machine| i64::from(machine.ran_project))
}

/// The tools `project` needs.
pub(crate) async fn needs(project: &str) -> laravel::Result<Vec<String>> {
    Ok((Project::find(project).await?).map_or_else(Vec::new, |project| project.needed()))
}

/// Of `needs`, the tools `runner` didn't find; none for a machine from before it reported them.
pub(crate) fn lacks(runner: &Device, needs: &[String]) -> Vec<String> {
    (runner.to_runner(true).tools.iter())
        .flat_map(|tools| needs.iter().filter(|tool| !tools.contains(tool)))
        .cloned()
        .collect()
}

/// Of the machines `ids`, those `project` ran on before: a session of it that the person still
/// has worked there. One that failed before its agent did anything left nothing on the machine,
/// and "it ran this project before" was said of a project's first session that way.
pub(crate) async fn ran(ids: &[String], project: &str) -> laravel::Result<Vec<String>> {
    db::table("sessions")
        .filter(
            db::col("runner_id").is_in(ids)
                & db::col("project_id").eq(project)
                & db::col("deleted_at").is_null(),
        )
        .filter(db::col("state").ne(State::Failed) | db::col("usage").is_not_null())
        .pluck("runner_id")
        .await
}

/// The person asked for a machine the rules could have used, and the rules pick another that
/// scores differently (between equals the pick is only the first name): their own choice, made without seeing the pick, says the pick was wrong. Agreeing says nothing:
/// the machine asked for may be a default, sent with every session.
pub fn overrode(facts: &Facts) -> bool {
    let Some(asked) = &facts.asked else {
        return false;
    };
    let ranking = rules(&facts.agent).rank(&facts.machines);
    let usable = |id: &String| {
        (ranking.candidates.iter()).find(|machine| &machine.id == id && machine.rejected.is_none())
    };
    (ranking.chosen.as_ref().and_then(usable))
        .zip(usable(asked))
        .is_some_and(|(pick, asked)| pick.scores != asked.scores)
}

/// The facts for a session of `agent` on `project`, with the machines they are about.
pub async fn facts(
    hub: &Hub,
    asked: Option<String>,
    agent: &str,
    project: &str,
) -> laravel::Result<(Facts, Vec<Device>)> {
    let runners = Device::query()
        .filter(Device::kind.eq(DeviceKind::Runner) & Device::revoked_at.is_null())
        .get()
        .await?;
    let ids: Vec<String> = runners.iter().map(|runner| runner.id.clone()).collect();
    let busy = Session::query()
        .filter(Session::runner_id.is_in(&ids) & Session::state.is_in(State::BUSY))
        .get()
        .await?;
    let ran = ran(&ids, project).await?;
    let needs = needs(project).await?;
    let machines = (runners.iter())
        .map(|runner| {
            let held = busy
                .iter()
                .filter(|session| session.runner_id == runner.id)
                .count();
            Machine {
                id: runner.id.clone(),
                name: runner.name.clone(),
                online: hub.online(&runner.id),
                agent_ready: runner
                    .to_runner(true)
                    .agents
                    .iter()
                    .any(|info| info.id == agent && info.ready),
                needs_update: runner.outdated() || runner.waits_to_update(),
                low_memory: runner.low_memory == Some(true),
                lacks: lacks(runner, &needs),
                free_slots: i64::from(runner.slots.unwrap_or(1))
                    - i64::try_from(held).unwrap_or(i64::MAX),
                ran_project: ran.contains(&runner.id),
            }
        })
        .collect();
    Ok((
        Facts {
            agent: agent.to_owned(),
            asked,
            machines,
        },
        runners,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn machine(name: &str, free_slots: i64) -> Machine {
        Machine {
            id: format!("dev_{name}"),
            name: name.into(),
            online: true,
            agent_ready: true,
            needs_update: false,
            low_memory: false,
            lacks: vec![],
            free_slots,
            ran_project: false,
        }
    }

    fn facts(machines: Vec<Machine>) -> Facts {
        Facts {
            agent: "claude".into(),
            asked: None,
            machines,
        }
    }

    #[test]
    fn the_most_free_slots_win_then_the_machine_that_knows_the_project() {
        let knows = Machine {
            ran_project: true,
            ..machine("b", 2)
        };
        let (decider, ranking) = decide(&facts(vec![machine("a", 1), knows, machine("c", 2)]));
        assert_eq!(
            (decider, ranking.chosen.as_deref()),
            ("rules", Some("dev_b"))
        );
    }

    #[test]
    fn a_machine_without_a_needed_tool_is_picked_only_when_none_has_them_all() {
        let bare = || Machine {
            lacks: vec!["go".into(), "docker".into()],
            ..machine("lab", 3)
        };
        let busy = Machine {
            low_memory: true,
            ..machine("build", 1)
        };
        let ranking = decide(&facts(vec![bare(), busy])).1;
        assert_eq!(ranking.chosen.as_deref(), Some("dev_build"));
        assert_eq!(
            decide(&facts(vec![bare()])).1.chosen.as_deref(),
            Some("dev_lab")
        );
    }

    #[test]
    fn a_machine_short_of_memory_loses_to_one_with_fewer_free_slots() {
        let swapping = Machine {
            low_memory: true,
            ..machine("laptop", 3)
        };
        let ranking = decide(&facts(vec![swapping, machine("server", 1)])).1;
        assert_eq!(ranking.chosen.as_deref(), Some("dev_server"));
        // Alone, it still gets the session: slow beats not at all.
        let alone = Machine {
            low_memory: true,
            ..machine("laptop", 3)
        };
        assert_eq!(
            decide(&facts(vec![alone])).1.chosen.as_deref(),
            Some("dev_laptop")
        );
        // Facts stored before Core knew a machine's memory still read.
        let old = serde_json::json!({ "id": "dev_a", "name": "a", "online": true, "agent_ready": true, "needs_update": false, "free_slots": 1, "ran_project": false });
        assert!(serde_json::from_value::<Machine>(old).is_ok_and(|machine| !machine.low_memory));
    }

    #[test]
    fn each_rule_that_leaves_no_machine_says_what_to_do() {
        let offline = Machine {
            online: false,
            ..machine("a", 1)
        };
        let no_agent = Machine {
            agent_ready: false,
            ..machine("a", 1)
        };
        let outdated = Machine {
            needs_update: true,
            ..machine("a", 1)
        };
        let said = |machines| decide(&facts(machines)).1.blocked.unwrap_or_default();
        assert_eq!(
            said(vec![]),
            "No machine is online. Join one, or start one that has joined."
        );
        assert_eq!(
            said(vec![offline]),
            "No machine is online. Join one, or start one that has joined."
        );
        assert_eq!(
            said(vec![no_agent]),
            "No online machine has claude ready. Install it on one in Machines."
        );
        assert_eq!(
            said(vec![outdated]),
            "Every machine with claude needs an update first. Update one in Machines."
        );
    }

    #[test]
    fn a_machine_the_person_asked_for_is_taken_even_offline() {
        let offline = Machine {
            online: false,
            ..machine("a", 0)
        };
        let asked = Facts {
            asked: Some("dev_a".into()),
            ..facts(vec![offline, machine("b", 5)])
        };
        let (decider, ranking) = decide(&asked);
        assert_eq!(
            (decider, ranking.chosen.as_deref()),
            ("human", Some("dev_a"))
        );
        let gone = Facts {
            asked: Some("dev_x".into()),
            ..facts(vec![machine("b", 5)])
        };
        assert_eq!(
            decide(&gone).1.blocked.as_deref(),
            Some("That machine was removed. Pick another one.")
        );
    }

    #[test]
    fn only_a_usable_machine_asked_for_over_the_pick_says_the_pick_was_wrong() {
        let asked = |id: &str, machines| Facts {
            asked: Some(id.into()),
            ..facts(machines)
        };
        assert!(overrode(&asked(
            "dev_a",
            vec![machine("a", 1), machine("b", 3)]
        )));
        // The pick itself, no choice at all, and a machine the rules couldn't have used.
        assert!(!overrode(&asked(
            "dev_b",
            vec![machine("a", 1), machine("b", 3)]
        )));
        assert!(!overrode(&facts(vec![machine("a", 1), machine("b", 3)])));
        // A machine that scores the same as the pick is as good as the pick.
        assert!(!overrode(&asked(
            "dev_b",
            vec![machine("a", 2), machine("b", 2)]
        )));
        let offline = Machine {
            online: false,
            ..machine("a", 1)
        };
        assert!(!overrode(&asked("dev_a", vec![offline, machine("b", 3)])));
    }

    #[test]
    fn recorded_facts_decide_the_same_again() {
        let facts = facts(vec![machine("a", 1), machine("b", 3)]);
        let again = serde_json::to_value(&facts)
            .ok()
            .and_then(|recorded| (KIND.again)(&recorded));
        assert_eq!(again, Some(decide(&facts).1));
    }
}
