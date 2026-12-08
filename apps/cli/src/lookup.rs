//! Machines and projects by the name (or id) a person types.

use ainkrad_protocol::api::{Project, Runner};
use ainkrad_runner::{Error, Result};

use crate::connection::Connection;

/// The item whose name (any case) or id is `wanted`.
pub fn named<'a, T>(
    items: &'a [T],
    wanted: &str,
    key: impl Fn(&T) -> (&str, String),
) -> Option<&'a T> {
    items.iter().find(|item| {
        let (name, id) = key(item);
        name.eq_ignore_ascii_case(wanted) || id == wanted
    })
}

/// The id of the machine named `wanted`.
pub fn machine_id(connection: &Connection, wanted: &str) -> Result<String> {
    let machines: Vec<Runner> = connection.get("/api/runners")?;
    named(&machines, wanted, |m| (&m.name, m.id.to_string()))
        .map(|m| m.id.to_string())
        .ok_or_else(|| {
            Error::Cli(format!(
                "No machine named `{wanted}`. See: ainkrad machines"
            ))
        })
}

/// The machine's name, `any` for none, or the id itself if Core no longer lists it.
pub fn machine_name(machines: &[Runner], id: Option<String>) -> String {
    match id {
        None => "any".into(),
        Some(id) => machines
            .iter()
            .find(|m| m.id.to_string() == id)
            .map_or(id, |m| m.name.clone()),
    }
}

/// A project by name or id; with none given, the only project.
pub fn project_id(connection: &Connection, wanted: Option<&str>) -> Result<String> {
    let projects: Vec<Project> = connection.get("/api/projects")?;
    let found = match (wanted, projects.as_slice()) {
        (Some(wanted), _) => named(&projects, wanted, |p| (&p.name, p.id.to_string())),
        (None, [only]) => Some(only),
        (None, []) => {
            return Err(Error::Cli(
                "No projects yet. Add one: ainkrad project add <name> --repo owner/name".into(),
            ));
        }
        (None, _) => {
            let names: Vec<&str> = projects.iter().map(|p| p.name.as_str()).collect();
            return Err(Error::Cli(format!(
                "Pick a project with -p: {}",
                names.join(", ")
            )));
        }
    };
    found.map(|p| p.id.to_string()).ok_or_else(|| {
        Error::Cli(format!(
            "No project named `{}`. See: ainkrad projects",
            wanted.unwrap_or_default()
        ))
    })
}
