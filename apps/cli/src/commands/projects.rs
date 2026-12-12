//! `projects` and `project add`.

use ainkrad_protocol::api::{Project, ProjectRepo, Runner};
use ainkrad_runner::{Error, Result};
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
                repo_names(p),
                machine_name(&machines, p.runner_id.as_ref().map(ToString::to_string)),
            ]
        });
        table(&["NAME", "REPOS", "MACHINE"], rows)
    });
    Ok(())
}

/// `ainkrad project add [<name>] [<repo>…] [--repo <repo>…] [-m machine]`.
pub fn add(
    items: Vec<String>,
    repos: Vec<String>,
    machine: Option<&str>,
    json: bool,
) -> Result<()> {
    let (name, urls) = name_and_repos(items, repos)?;
    let connection = Connection::load()?;
    let runner_id = machine
        .map(|wanted| machine_id(&connection, wanted))
        .transpose()?;
    let repos: Vec<_> = urls.iter().map(|url| json!({ "url": url })).collect();
    let body = json!({ "name": name, "repos": repos, "runner_id": runner_id });
    let project: Project = connection.send("POST", "/api/projects", Some(&body))?;
    show(json, &project, |p| {
        let repos = match p.repos.as_slice() {
            [] => String::new(),
            [one] => one
                .default_branch
                .as_ref()
                .map_or(String::new(), |b| format!(" (branch {b})")),
            _ => format!(" (repos {})", repo_names(p)),
        };
        vec![format!(
            "Added {}{repos}. Start a session: ainkrad run -p {} \"<prompt>\"",
            p.name, p.name
        )]
    });
    Ok(())
}

/// The project's name and its repo URLs from what was typed: a word without `/` or `:` is the
/// name, the rest are repos. With no name, the first repo's own.
fn name_and_repos(items: Vec<String>, repos: Vec<String>) -> Result<(String, Vec<String>)> {
    let (names, typed): (Vec<_>, Vec<_>) = items
        .into_iter()
        .partition(|item| !item.contains(['/', ':']));
    let urls: Vec<String> = typed.iter().chain(&repos).map(|r| repo_url(r)).collect();
    match (names.as_slice(), urls.first()) {
        ([name], _) => Ok((name.clone(), urls)),
        ([], Some(first)) => Ok((ProjectRepo::name_from_url(first).to_owned(), urls)),
        ([], None) => Err(Error::Cli(
            "Name the project, or give its repos: ainkrad project add owner/name".into(),
        )),
        _ => Err(Error::Cli(format!(
            "Give one name, not {}. Repos are owner/name or a URL.",
            names.join(", ")
        ))),
    }
}

/// The names of a project's repos, or `-` for none.
fn repo_names(project: &Project) -> String {
    if project.repos.is_empty() {
        return "-".into();
    }
    let names: Vec<&str> = project.repos.iter().map(|r| r.name.as_str()).collect();
    names.join(", ")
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
    use super::{name_and_repos, repo_names, repo_url};
    use ainkrad_protocol::api::Project;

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

    #[test]
    fn a_word_names_the_project_and_the_rest_are_repos() {
        let typed = |items: &[&str], repos: &[&str]| {
            name_and_repos(
                items.iter().map(ToString::to_string).collect(),
                repos.iter().map(ToString::to_string).collect(),
            )
            .ok()
        };
        let api = "https://github.com/example/lanterna-api.git".to_owned();
        let web = "https://github.com/example/lanterna-web.git".to_owned();
        assert_eq!(
            typed(&["example/lanterna-api", "example/lanterna-web"], &[]),
            Some(("lanterna-api".into(), vec![api.clone(), web.clone()]))
        );
        assert_eq!(
            typed(
                &["lanterna", "example/lanterna-api"],
                &["example/lanterna-web"]
            ),
            Some(("lanterna".into(), vec![api.clone(), web]))
        );
        assert_eq!(
            typed(&["demo"], &["example/lanterna-api"]),
            Some(("demo".into(), vec![api]))
        );
        assert_eq!(typed(&["notes"], &[]), Some(("notes".into(), vec![])));
        assert_eq!(typed(&[], &[]), None);
        assert_eq!(typed(&["a", "b"], &[]), None);
    }

    #[test]
    fn projects_list_their_repos_by_name() {
        let project = |repos: serde_json::Value| -> Project {
            serde_json::from_value(serde_json::json!({
                "id": "prj_1", "name": "lanterna", "repo_url": null, "default_branch": null,
                "runner_id": null, "created_at": "2026-12-04T10:00:00Z",
                "updated_at": "2026-12-04T10:00:00Z", "repos": repos
            }))
            .unwrap()
        };
        let repo = |name: &str, position: u32| serde_json::json!({ "id": "rep_1", "name": name, "repo_url": "x", "default_branch": null, "position": position });
        assert_eq!(repo_names(&project(serde_json::json!([]))), "-");
        assert_eq!(
            repo_names(&project(serde_json::json!([
                repo("api", 0),
                repo("web", 1)
            ]))),
            "api, web"
        );
    }
}
