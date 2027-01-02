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

    /// The pull request opened from `branch` in `repo` (any repo when nil). In a repo, a name that misses the branch
    /// the agent made (a guessed one, 2026-12-26 live pass) falls back to that repo's latest pull request.
    func pullRequest(_ branch: String?, in repo: String?) -> URL? {
        let all = branches ?? []
        let named = all.first { $0.name == branch && (repo == nil || $0.repo == repo) }
        let latest = repo.flatMap { repo in all.last { $0.repo == repo && $0.prUrl != nil } }
        return (named?.prUrl ?? latest?.prUrl).flatMap(URL.init(string:))
    }
}

extension URL {
    /// A pull request's number as people write it, "#13", from its GitHub address.
    var pullRequestNumber: String { "#\(lastPathComponent)" }
}

extension SessionsModel {
    /// Pushes one of the session's branches (`branch`, or the one the agent is on) and opens its pull request, then
    /// shows it. Changes the agent made without a branch go up on one named from the session's title. With `update`,
    /// the pull request is open already: its new changes go up to it, and a toast says so unless `quiet`. Across
    /// repos, `repo` says which repo's branch. True once Core took it.
    @discardableResult
    func openPullRequest(
        _ id: String, repo: String? = nil, branch: String? = nil, update: Bool = false, quiet: Bool = false,
        words: PullRequestWords? = nil
    ) async -> Bool {
        guard let session = stores.sessions[id] else { return false }
        let name = branch ?? session.branch ?? session.suggestedBranch
        pushing = id
        defer { pushing = nil }
        let body = Operations.OpenSessionPullRequest.Input.Body.JsonPayload(repo: repo, branch: name)
            .withSettings(defaults).with(words)
        return await send { core throws(CoreError) in
            let session = try await core.call {
                try await $0.openSessionPullRequest(path: .init(id: id), body: .json(body)).ok.body.json
            }
            self.stores.sessions.upsert(session)
            let url = session.pullRequest(name, in: repo)
            let open = url.map { url in ToastAction.custom("Open") { NSWorkspace.shared.open(url) } }
            let place = repo.map { " in \($0)" } ?? ""
            if quiet {
                return
            } else if update {
                self.showToast(ToastItem("Pushed the new changes\(place)", action: open))
            } else if let url {
                // Said, with a way back to it, rather than switching to the browser unasked.
                self.showToast(ToastItem("Opened pull request \(url.pullRequestNumber)\(place)", action: open))
            }
        }
    }

    /// The sheet's Push and Open across repos: opens each repo's pull request, one after the other; a repo whose pull
    /// request is open already just shows it. Stops at the first that fails, so its reason stays. True when all have one.
    func openPullRequests(_ id: String, words: PullRequestWords? = nil) async -> Bool {
        guard let session = stores.sessions[id] else { return false }
        for head in session.repoHeads {
            if let url = head.prUrl.flatMap(URL.init(string:)) {
                NSWorkspace.shared.open(url)
            } else if !(await openPullRequest(id, repo: head.repo, branch: head.name, words: words)) {
                return false
            }
        }
        return true
    }

    /// Its open pull request may lack changes, so the header and ••• offer Push New Changes: the thread shows an edit
    /// or commit after the last push, or isn't loaded yet, so nothing says the pull request has it all.
    func needsPush(_ id: String) -> Bool { stores.histories[id].map(\.editedSincePush) ?? true }

    /// Across repos: pushes every repo whose pull request is open, then says so once.
    func pushNewChanges(_ id: String) async {
        guard let session = stores.sessions[id] else { return }
        var pushed: [String] = []
        for head in session.repoHeads where head.prUrl != nil {
            if await openPullRequest(id, repo: head.repo, branch: head.name, update: true, quiet: true) {
                pushed.append(head.repo ?? head.name)
            }
        }
        guard !pushed.isEmpty else { return }
        showToast(ToastItem("Pushed the new changes in \(pushed.formatted(.list(type: .and)))"))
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

extension Operations.OpenSessionPullRequest.Input.Body.JsonPayload {
    /// With what the sheet chose. Blank is left to Core: the last commit, what the commits say, the branch it grew from.
    func with(_ words: PullRequestWords?) -> Self {
        guard let words else { return self }
        let filled = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text }
        var body = self
        (body.title, body.body, body.base, body.draft) = (
            filled(words.title), filled(words.body), filled(words.base), words.draft
        )
        return body
    }
}
