//! `projects` and `project add`.

use ainkrad_protocol::api::{Project, Runner};
use ainkrad_runner::Result;
use serde_json::json;

use crate::connection::Connection;
use crate::lookup::{machine_id, machine_name};
use crate::output::{show, table};

/// `ainkrad projects`.
pub fn list(json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let projects: Vec<Project> = connection.get("/api/projects")?;
    let machines: Vec<Runner> = connection.get("/api/runners")?;
    show(json, &projects, |projects| {
        if projects.is_empty() {
            return vec![
                "No projects yet. Add one: ainkrad project add <name> --repo owner/name".into(),
            ];
        }
        let rows = projects.iter().map(|p| {
            vec![
                p.name.clone(),
                p.repo_url.clone().unwrap_or_else(|| "-".into()),
                p.default_branch.clone().unwrap_or_else(|| "default".into()),
                machine_name(&machines, p.runner_id.as_ref().map(ToString::to_string)),
            ]
        });
        table(&["NAME", "REPO", "BRANCH", "MACHINE"], rows)
    });
    Ok(())
}

/// `ainkrad project add <name> [--repo owner/name|URL] [-m machine]`.
pub fn add(name: &str, repo: Option<&str>, machine: Option<&str>, json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let runner_id = machine
        .map(|wanted| machine_id(&connection, wanted))
        .transpose()?;
    let body = json!({ "name": name, "repo_url": repo.map(repo_url), "runner_id": runner_id });
    let project: Project = connection.send("POST", "/api/projects", Some(&body))?;
    show(json, &project, |p| {
        let branch = p
            .default_branch
            .as_ref()
            .map_or(String::new(), |b| format!(" (branch {b})"));
        vec![format!(
            "Added {}{branch}. Start a session: ainkrad run -p {} \"<prompt>\"",
            p.name, p.name
        )]
    });
    Ok(())
}

/// `owner/name` is a GitHub repo; anything else is taken as a URL.
fn repo_url(repo: &str) -> String {
    let plain = repo.split('/').count() == 2 && !repo.contains(':') && !repo.starts_with('.');
    if plain {
        format!("https://github.com/{}.git", repo.trim_end_matches(".git"))
    } else {
        repo.to_owned()
    }
}

#[cfg(test)]
mod tests {
    use super::repo_url;

    #[test]
    fn owner_slash_name_is_a_github_repo() {
        assert_eq!(
            repo_url("example/demo"),
            "https://github.com/example/demo.git"
        );
        assert_eq!(
            repo_url("example/demo.git"),
            "https://github.com/example/demo.git"
        );
        assert_eq!(repo_url("git@gitlab.com:a/b.git"), "git@gitlab.com:a/b.git");
        assert_eq!(repo_url("https://gitlab.com/a/b"), "https://gitlab.com/a/b");
    }
}
