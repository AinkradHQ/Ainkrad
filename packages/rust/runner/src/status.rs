//! `ainkrad machine status`, and the agent list `join` prints: what this machine is joined to,
//! and which agents work here.

use crate::agents;
use crate::state::State;
use crate::{Error, Result};

/// The lines to print: the Core it is joined to, then one line per agent.
pub fn report(state: &State) -> Result<Vec<String>> {
    let mut lines = vec![match state.credentials()? {
        Some(credentials) => format!(
            "Joined to {} as {}.",
            credentials.core_url, credentials.device_id
        ),
        None => "Not joined to a Core yet.".to_owned(),
    }];
    lines.push(format!("Service: {}.", crate::service::state()?));
    lines.extend(agent_lines(state)?);
    Ok(lines)
}

/// One line per configured agent: ready, or why not.
pub fn agent_lines(state: &State) -> Result<Vec<String>> {
    let config = state.config()?;
    let io = |source| Error::Io {
        path: state.dir().to_owned(),
        source,
    };
    let runtime = tokio::runtime::Runtime::new().map_err(io)?;
    let found = runtime.block_on(agents::probe_all(&config, state.dir()));
    if found.is_empty() {
        return Ok(vec!["No agents in config.toml.".to_owned()]);
    }
    Ok(found
        .into_iter()
        .map(|agent| match agent.error {
            None => format!("  ready      {}", agent.name),
            Some(why) => format!("  not ready  {}: {why}", agent.name),
        })
        .collect())
}
