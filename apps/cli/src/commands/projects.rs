//! `projects`, `project add` and `project facts`.

use ainkrad_protocol::api::{FetchState, Project, ProjectFacts, ProjectRepo, RepoFacts, Runner};
use ainkrad_runner::{Error, Result};
use serde_json::json;

use crate::connection::Connection;
use crate::lookup::{machine_id, machine_name, project_id};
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

/// `ainkrad project facts [<name>]`.
pub fn facts(name: Option<&str>, refresh: bool, json: bool) -> Result<()> {
    let connection = Connection::load()?;
    let id = project_id(&connection, name)?;
    let query = if refresh { "?refresh=true" } else { "" };
    let facts: ProjectFacts = connection.get(&format!("/api/projects/{id}/facts{query}"))?;
    show(json, &facts, |facts| facts_table(&facts.repos));
    Ok(())
}

/// One row per repo; a repo whose facts couldn't be fetched says why in the last column.
fn facts_table(repos: &[RepoFacts]) -> Vec<String> {
    let rows = repos.iter().map(|repo| {
        let fetched = repo.fetch_state == FetchState::Ok;
        let counted = |n: usize| if fetched { n.to_string() } else { "-".into() };
        let languages: Vec<String> = (repo.languages.iter().take(3))
            .map(|l| format!("{} {:.0}%", l.name, l.share * 100.0))
            .collect();
        vec![
            repo.repo.clone(),
            if languages.is_empty() {
                "-".into()
            } else {
                languages.join(", ")
            },
            counted(repo.commits_this_month as usize),
            counted(repo.open_pull_requests.len()),
            match (fetched, &repo.reason) {
                (true, _) => "ok".into(),
                (false, Some(reason)) => reason.clone(),
                (false, None) => "can't fetch".into(),
            },
        ]
    });
    table(
        &[
            "REPO",
            "LANGUAGES",
            "COMMITS THIS MONTH",
            "OPEN PRS",
            "FACTS",
        ],
        rows,
    )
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
        ([], Some(_)) => Ok((shared_name(&urls), urls)),
        ([], None) => Err(Error::Cli(
            "Name the project, or give its repos: ainkrad project add owner/name".into(),
        )),
        _ => Err(Error::Cli(format!(
            "Give one name, not {}. Repos are owner/name or a URL.",
            names.join(", ")
        ))),
    }
}

/// A project's name from its repos, as the app picks it: their shared prefix (ledger-api + ledger-web =
/// "Ledger"), else the first repo's name, in title case.
fn shared_name(urls: &[String]) -> String {
    let names: Vec<&str> = urls.iter().map(|u| ProjectRepo::name_from_url(u)).collect();
    let mut prefix = names[0].to_owned();
    for name in &names[1..] {
        while !name.starts_with(&prefix) {
            prefix.pop();
        }
    }
    let prefix = prefix.trim_end_matches(['-', '_', '.']);
    let base = if names.len() > 1 && prefix.chars().count() > 2 {
        prefix
    } else {
        names[0]
    };
    base.split(['-', '_', '.'])
        .filter(|w| !w.is_empty())
        .map(|w| w[..1].to_uppercase() + &w[1..])
        .collect::<Vec<_>>()
        .join(" ")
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
    use super::{facts_table, name_and_repos, repo_names, repo_url};
    use ainkrad_protocol::api::{Project, RepoFacts};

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
            Some(("Lanterna".into(), vec![api.clone(), web.clone()]))
        );
        // One repo, or repos with no shared start: the first one's name, in title case.
        assert_eq!(
            typed(&["example/ledger-api"], &[]).map(|(name, _)| name),
            Some("Ledger Api".into())
        );
        assert_eq!(
            typed(&["example/api", "example/web"], &[]).map(|(name, _)| name),
            Some("Api".into())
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

    #[test]
    fn facts_show_the_top_three_languages_and_why_a_repo_has_none() {
        let repo =
            |value: serde_json::Value| -> RepoFacts { serde_json::from_value(value).unwrap() };
        let api = repo(
            serde_json::json!({ "repo": "api", "fetch_state": "ok", "commits_this_month": 42,
            "languages": [{ "name": "Rust", "share": 0.6 }, { "name": "Swift", "share": 0.3 },
                { "name": "Shell", "share": 0.06 }, { "name": "Make", "share": 0.04 }],
            "open_pull_requests": [{ "number": 7, "title": "x", "url": "u", "branch": "b",
                "author": null, "created_at": "2026-12-09T09:00:00Z", "draft": false }] }),
        );
        let docs = repo(
            serde_json::json!({ "repo": "docs", "fetch_state": "cant_fetch",
            "reason": "Facts come from GitHub repos only." }),
        );
        assert_eq!(
            facts_table(&[api, docs]),
            [
                "REPO  LANGUAGES                      COMMITS THIS MONTH  OPEN PRS  FACTS",
                "api   Rust 60%, Swift 30%, Shell 6%  42                  1         ok",
                "docs  -                              -                   -         Facts come from GitHub repos only.",
            ]
        );
    }
}
