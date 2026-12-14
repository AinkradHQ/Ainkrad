import AinkradKit
import AinkradUI
import AppKit
import Foundation

typealias SessionBranch = Components.Schemas.SessionBranch

/// A session across repos: each repo has its own branch and its own pull request, so every push, rename and revert says
/// which repo (contracts: `repo`, required across repos). A session in one repo leaves `repo` out, as before.
extension Session {
    /// It made branches in more than one repo.
    var spansRepos: Bool { repoNames.count > 1 }

    /// Each repo's branch made last there (the one it is on), first repo first; empty for a session in one repo.
    var repoHeads: [SessionBranch] {
        guard spansRepos else { return [] }
        return repoNames.compactMap { repo in (branches ?? []).last { $0.repo == repo } }
    }

    /// The pull request opened from `branch` in `repo` (any repo when nil).
    func pullRequest(_ branch: String?, in repo: String?) -> URL? {
        (branches ?? []).first { $0.name == branch && (repo == nil || $0.repo == repo) }?.prUrl
            .flatMap(URL.init(string:))
    }
}

extension SessionsModel {
    /// Pushes one of the session's branches (`branch`, or the one the agent is on) and opens its pull request, then
    /// shows it. Changes the agent made without a branch go up on one named from the session's title. With `update`,
    /// the pull request is open already: its new changes go up to it, and a toast says so. Across repos, `repo` says
    /// which repo's branch.
    func openPullRequest(_ id: String, repo: String? = nil, branch: String? = nil, update: Bool = false) async {
        guard let session = stores.sessions[id] else { return }
        let name = branch ?? session.branch ?? session.suggestedBranch
        pushing = id
        defer { pushing = nil }
        let body = Operations.OpenSessionPullRequest.Input.Body.JsonPayload(repo: repo, branch: name)
            .withSettings(defaults)
        await send { core throws(CoreError) in
            let session = try await core.call {
                try await $0.openSessionPullRequest(path: .init(id: id), body: .json(body)).ok.body.json
            }
            self.stores.sessions.upsert(session)
            if update {
                self.showToast(ToastItem("Pull request is up to date"))
            } else if let url = session.pullRequest(name, in: repo) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// The header's button across repos: opens each repo's pull request, one after the other, without asking; a repo
    /// whose pull request is open already just shows it.
    func openPullRequests(_ id: String) async {
        guard let session = stores.sessions[id] else { return }
        for head in session.repoHeads {
            if let url = head.prUrl.flatMap(URL.init(string:)) {
                NSWorkspace.shared.open(url)
            } else {
                await openPullRequest(id, repo: head.repo, branch: head.name)
            }
        }
    }

    /// Renames the branch the session is on (in `repo`, across repos), or names one for changes made without.
    func nameBranch(_ id: String, to name: String, repo: String? = nil) async {
        naming = nil
        namingRepo = nil
        await send { core throws(CoreError) in
            let session = try await core.call {
                try await $0.nameSessionBranch(path: .init(id: id), body: .json(.init(repo: repo, name: name))).ok.body
                    .json
            }
            self.stores.sessions.upsert(session)
        }
    }
}
