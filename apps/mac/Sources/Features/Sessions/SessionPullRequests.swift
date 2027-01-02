import AinkradKit
import AinkradUI
import Foundation

/// What the pull request sheet is open for.
struct PullRequestAsk: Equatable {
    enum Kind: Equatable {
        /// Push one branch and open its pull request.
        case open
        /// Across repos: open every repo's pull request, with the same words.
        case openAll
        /// Change the open one's title and description, or mark it ready for review.
        case edit
    }

    let session: String
    var repo: String?
    var branch: String?
    var kind: Kind = .open
}

/// What the person chose in the sheet before a pull request opens. Blank is left to Core.
struct PullRequestWords: Equatable {
    var title = ""
    var body = ""
    /// The branch it goes into.
    var base = ""
    var draft = true

    /// More changed files than this, and the sheet starts as a draft whatever Settings say.
    // ponytail: files, not commits: the machine counts commits only when it pushes. Use commits once it reports them.
    static let large = 50
}

typealias PullRequestText = Components.Schemas.PullRequestText

/// A pull request is looked at before it opens, and can be fixed after (Ahmed, 2027-01-01: "the sheet every time").
/// On the walk one opened at a click with a commit subject as its title and 541 commits behind it.
extension SessionsModel {
    /// Opens the sheet for a session's branch: to open its pull request, or to edit the open one.
    func askPullRequest(
        _ id: String, repo: String? = nil, branch: String? = nil, kind: PullRequestAsk.Kind = .open
    ) {
        selection = id
        pullRequestAsk = PullRequestAsk(session: id, repo: repo, branch: branch, kind: kind)
    }

    /// What the sheet starts with: the session's title, its last report as the description, the branch its own
    /// grew from, and a draft when the project (or Settings) say so or the change is large.
    func pullRequestStart(_ ask: PullRequestAsk) -> PullRequestWords {
        guard let session = stores.sessions[ask.session] else { return PullRequestWords() }
        let name = ask.branch ?? session.branch
        let grewFrom = (session.branches ?? []).first { $0.name == name && (ask.repo == nil || $0.repo == ask.repo) }?
            .base
        var large = false
        if case .loaded(let files) = changes[ask.session] { large = files.count > PullRequestWords.large }
        return PullRequestWords(
            title: session.title, body: stores.lastReport(of: ask.session) ?? "",
            base: ask.kind == .open ? grewFrom ?? "" : "",
            draft: ProjectHow.drafts(of: stores.projects[session.projectId], defaults) || large)
    }

    /// The sheet's Push and Open. A draft choice the person changed is kept as Settings → Projects' own.
    func openPullRequest(from ask: PullRequestAsk, _ words: PullRequestWords) async {
        // A project with its own choice keeps it: one sheet's answer isn't the starting value for all of them.
        let own = stores.sessions[ask.session].flatMap { stores.projects[$0.projectId] }?.prDraft
        if own == nil, words.draft != pullRequestStart(ask).draft {
            defaults.set(words.draft, forKey: Prefs.prDraft.key)
        }
        pullRequestAsk = nil
        if ask.kind == .openAll {
            await openPullRequests(ask.session, words: words)
        } else {
            await openPullRequest(ask.session, repo: ask.repo, branch: ask.branch, words: words)
        }
    }

    /// The open pull request as GitHub has it now, for the sheet that edits it.
    func pullRequestText(_ ask: PullRequestAsk) async -> PullRequestText? {
        var text: PullRequestText?
        await send { core throws(CoreError) in
            text = try await core.call {
                try await $0.getSessionPullRequest(
                    path: .init(id: ask.session), query: .init(repo: ask.repo, branch: ask.branch)
                ).ok.body.json
            }
        }
        return text
    }

    /// Changes its title and description on GitHub, and takes it out of draft when `ready`.
    func savePullRequest(_ ask: PullRequestAsk, title: String, body: String, ready: Bool) async -> PullRequestText? {
        var text: PullRequestText?
        await send { core throws(CoreError) in
            text = try await core.call {
                try await $0.updateSessionPullRequest(
                    path: .init(id: ask.session),
                    body: .json(
                        .init(repo: ask.repo, branch: ask.branch, title: title, body: body, ready: ready ? true : nil))
                ).ok.body.json
            }
        }
        if let text {
            showToast(
                ToastItem(
                    ready ? "Pull request #\(text.number) is ready for review" : "Pull request #\(text.number) saved"))
        }
        return text
    }
}

extension CoreStores {
    /// The last thing a session's agent said: its report of what it did, which starts a pull request's description.
    func lastReport(of id: String) -> String? {
        (histories[id]?.items ?? []).reversed().lazy.compactMap { item -> String? in
            if case .message(let message) = item.content { message.text } else { nil }
        }.first
    }
}
