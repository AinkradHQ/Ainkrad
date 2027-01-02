use super::*;

fn agent(installable: bool, ready: bool) -> AgentInfo {
    AgentInfo {
        id: "gemini".into(),
        name: "Antigravity".into(),
        ready,
        error: None,
        installable,
        installing: false,
        needs_login: false,
        modes: vec![],
        models: vec![],
        asks: None,
    }
}

#[test]
fn a_check_from_before_an_install_ended_does_not_undo_it() {
    let agents = AgentList::new(vec![agent(true, false)]);
    let since = agents.installs();
    assert!(agents.start_installing("gemini"));
    assert!(!agents.start_installing("gemini"), "one install at a time");
    // A check finishing mid-install keeps it installing.
    agents.checked(vec![agent(true, false)], since);
    assert!(agents.list()[0].installing);
    agents.installed(agent(false, true));
    // A check that started before the install ended is stale.
    agents.checked(vec![agent(true, false)], since);
    assert!(agents.list()[0].ready);
    assert!(!agents.start_installing("gemini"), "not missing any more");
}

#[test]
fn a_re_check_that_times_out_keeps_a_ready_agent_ready_but_a_real_failure_does_not() {
    let agents = AgentList::new(vec![agent(false, true)]);
    let failed = |why: &str| AgentInfo {
        error: Some(why.into()),
        ..agent(false, false)
    };
    agents.checked(
        vec![failed("It didn't answer within 180 s.")],
        agents.installs(),
    );
    assert!(agents.list()[0].ready);
    agents.checked(
        vec![failed("It stopped while starting.")],
        agents.installs(),
    );
    assert!(!agents.list()[0].ready);
}
