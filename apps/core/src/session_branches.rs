//! A session's branches as its machine reports them (see [`Snapshot::branches`]): which exist in
//! each repo, which is checked out, and which keep their place for their pull request.

use ainkrad_protocol::api::{self, RepoBranches};

use crate::session_state::Snapshot;

impl Snapshot {
    /// Takes the branches the machine reports: a single repo's in `current` and `names`, or each
    /// repo's in `repos` across repos.
    pub fn branches(&mut self, current: Option<String>, names: &[String], repos: &[RepoBranches]) {
        if repos.is_empty() {
            let only = self.repos.first().map(|repo| repo.name.clone());
            self.take(only.as_deref(), current.clone(), names);
            self.branch = current;
            return;
        }
        for reported in repos {
            self.take(
                Some(&reported.repo),
                reported.current.clone(),
                &reported.names,
            );
        }
        let focused = self
            .repos
            .iter()
            .find(|repo| self.focus.as_ref() == Some(&repo.name))
            .and_then(|repo| repo.current.clone());
        self.branch = focused.or_else(|| self.repos.iter().find_map(|repo| repo.current.clone()));
    }

    /// One repo's branches: new ones join the end of the list, gone ones leave it unless they
    /// have a pull request, which outlives its local branch.
    fn take(&mut self, repo: Option<&str>, current: Option<String>, names: &[String]) {
        let here = |branch: &api::SessionBranch| branch.repo.as_deref() == repo;
        self.branches
            .retain(|b| !here(b) || b.pr_url.is_some() || names.contains(&b.name));
        for name in names {
            if !self.branches.iter().any(|b| here(b) && &b.name == name) {
                self.branches.push(api::SessionBranch {
                    repo: repo.map(str::to_owned),
                    name: name.clone(),
                    pr_url: None,
                });
            }
        }
        if let Some(stored) = self
            .repos
            .iter_mut()
            .find(|r| Some(r.name.as_str()) == repo)
        {
            stored.current = current;
        }
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use ainkrad_protocol::api::{RepoBranches, Update};
    use serde_json::{Value, json};

    use crate::models::{SessionRepo, State};
    use crate::session_state::{Input, Snapshot, apply};

    fn session(state: State) -> Snapshot {
        Snapshot {
            state,
            title: "Fix it".into(),
            pending_ask: None,
            usage: None,
            error: None,
            step: None,
            step_call: None,
            branch: None,
            branches: Vec::new(),
            repos: Vec::new(),
            focus: None,
        }
    }

    fn row(update: Value) -> Update {
        serde_json::from_value(update).unwrap()
    }

    #[test]
    fn branches_follow_the_machine_and_pull_requests_stay() {
        let mut s = session(State::Working);
        let names = |list: &[&str]| list.iter().map(|n| (*n).to_owned()).collect::<Vec<_>>();
        apply(
            &mut s,
            Input::Row(&row(
                json!({ "kind": "branches", "data": { "current": "feat/a", "names": ["feat/a"] } }),
            )),
        );
        s.branches[0].pr_url = Some("https://github.com/o/r/pull/1".into());
        s.branches(Some("fix/b".into()), &names(&["fix/b", "docs/c"]), &[]);
        let listed: Vec<_> = s.branches.iter().map(|b| b.name.as_str()).collect();
        // feat/a was deleted locally, but its pull request keeps it listed.
        assert_eq!(listed, ["feat/a", "fix/b", "docs/c"]);
        assert_eq!(s.branch.as_deref(), Some("fix/b"));
        s.branches(None, &[], &[]);
        assert_eq!(s.branches.len(), 1);
        assert_eq!(s.branch, None);
    }

    #[test]
    fn branches_across_repos_keep_their_repo_and_the_focus_leads() {
        let repo = |name: &str| SessionRepo {
            name: name.into(),
            url: format!("https://github.com/o/{name}.git"),
            base: "main".into(),
            current: None,
        };
        let mut s = session(State::Working);
        s.repos = vec![repo("api"), repo("web")];
        s.focus = Some("web".into());
        apply(
            &mut s,
            Input::Row(&row(
                json!({ "kind": "branches", "data": { "names": [], "repos": [
                { "repo": "api", "current": "feat/x", "names": ["feat/x"] },
                { "repo": "web", "current": "feat/y", "names": ["feat/y"] } ] } }),
            )),
        );
        let listed: Vec<_> = (s.branches.iter())
            .map(|b| (b.repo.as_deref(), b.name.as_str()))
            .collect();
        assert_eq!(listed, [(Some("api"), "feat/x"), (Some("web"), "feat/y")]);
        assert_eq!(s.branch.as_deref(), Some("feat/y"));
        // A report for one repo leaves the other's branches as they were.
        let api = RepoBranches {
            repo: "api".into(),
            current: None,
            names: vec![],
        };
        s.branches(None, &[], &[api]);
        assert_eq!(s.branches.len(), 1);
        assert_eq!(
            (s.repos[0].current.as_deref(), s.branch.as_deref()),
            (None, Some("feat/y"))
        );
    }
}
