import AinkradKit
import Foundation

extension Operations.CreateSession.Input.Body.JsonPayload {
    /// A new AI Session as Settings say it starts: the permission lanes allowed without asking (contracts C2, `allow`)
    /// and the branch prefix (C3, `branch_prefix`). Every `POST /sessions` goes through here.
    func withSettings(_ defaults: UserDefaults) -> Self {
        var body = self
        body.allow = PermissionLane.allowList(defaults).compactMap { .init(rawValue: $0) }
        body.branchPrefix = Prefs.branchPrefix(defaults)
        return body
    }

    /// Pins the session to one of its agent's accounts (contracts C6, `login_id`); nil leaves Core to pick the first
    /// ready one and switch when it hits a limit.
    func pinned(to login: String?) -> Self {
        var body = self
        body.loginId = login
        return body
    }
}

extension Operations.OpenSessionPullRequest.Input.Body.JsonPayload {
    /// A pull request as Settings → Projects say it opens: as a draft or ready, and who is asked to review (contracts
    /// C4, `draft` and `reviewers`).
    func withSettings(_ defaults: UserDefaults) -> Self {
        var body = self
        body.draft = Prefs.prDraft.read(defaults)
        let reviewers = Array(Reviewers.stored(defaults).prefix(15))
        body.reviewers = reviewers.isEmpty ? nil : reviewers
        return body
    }
}
