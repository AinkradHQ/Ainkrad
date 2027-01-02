import AinkradKit
import AinkradUI
import AppKit

/// What can be done to a session: the header's ••• menu and its row's right-click menu.
@MainActor
enum SessionActions {
    /// Only what applies now: a menu hides the rest rather than greying it out.
    static func items(_ session: Session, _ model: SessionsModel) -> [CoreDropdownItem] {
        work(session, model) + pullRequests(session, model) + otherBranches(session, model)
            + elsewhere(session, model) + keeping(session, model)
    }

    /// Stop, Review Changes, Copy Last Answer, Open Terminal, Rename… and Copy Branch Name.
    private static func work(_ session: Session, _ model: SessionsModel) -> [CoreDropdownItem] {
        var items: [CoreDropdownItem] = []
        // Waiting for an answer is still its turn: Stop ends it without answering.
        if session.state.isRunning || session.state == .asking {
            items.append(CoreDropdownItem("Stop", symbol: "stop") { Task { await model.stop(session.id) } })
        }
        if session.state != .starting, model.hasChanges(session.id) {
            items.append(
                CoreDropdownItem("Review Changes", symbol: "plusminus") {
                    model.selection = session.id
                    model.open(.changes)
                })
        }
        // Once its conversation is loaded.
        if let answer = lastAnswer(model.stores.histories[session.id]?.items ?? []) {
            items.append(
                CoreDropdownItem("Copy Last Answer", symbol: "doc.on.doc") {
                    CoreClipboard.copy(answer)
                    model.showToast(ToastItem("Copied its last answer"))
                })
        }
        items.append(
            CoreDropdownItem("Open Terminal", symbol: "terminal") {
                model.selection = session.id
                model.open(.terminal)
            })
        items.append(
            CoreDropdownItem("Rename…", symbol: "pencil") {
                model.selection = session.id
                model.renaming = session.id
            })
        if let branch = session.branch {
            items.append(
                CoreDropdownItem("Copy Branch Name", symbol: "arrow.triangle.branch") { CoreClipboard.copy(branch) })
        }
        return items
    }

    /// What it said last, as written (Markdown); nil before it answered.
    static func lastAnswer(_ items: [SessionTimeline.Item]) -> String? {
        for item in items.reversed() {
            guard case .message(let message) = item.content else { continue }
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return nil
    }

    /// The pull request of the branch it is on: open it, view it and push to it, and rename the branch before it opens.
    /// Viewing is always there; the rest waits while the agent works on the files (Core takes no push then).
    private static func pullRequests(_ session: Session, _ model: SessionsModel) -> [CoreDropdownItem] {
        let free = session.canOpenPullRequest
        if session.spansRepos { return session.repoHeads.flatMap { repoItems(session, $0, model, free: free) } }
        var items: [CoreDropdownItem] = []
        let changed = model.mayHaveChanges(session)
        let url = session.pullRequest(session.branch)
        if let url {
            items.append(
                CoreDropdownItem("View Pull Request", symbol: "arrow.up.right.square") { NSWorkspace.shared.open(url) })
            items.append(
                CoreDropdownItem("Edit Pull Request…", symbol: "pencil") {
                    model.askPullRequest(session.id, kind: .edit)
                })
            // A turn after the pull request opened leaves its changes here until they are pushed.
            if free, changed, model.needsPush(session.id) {
                items.append(
                    CoreDropdownItem("Push New Changes", symbol: "arrow.up.circle", enabled: model.pushing == nil) {
                        Task { await model.openPullRequest(session.id, update: true) }
                    })
            }
        } else if free, changed {
            items.append(
                CoreDropdownItem("Open Pull Request…", symbol: "arrow.triangle.pull", enabled: model.pushing == nil) {
                    model.askPullRequest(session.id)
                })
        }
        // Its name can change until its pull request opens.
        if free, url == nil, session.branch != nil || changed {
            items.append(
                CoreDropdownItem("Rename Branch…", symbol: "character.cursor.ibeam") {
                    model.selection = session.id
                    model.naming = session.id
                })
        }
        return items
    }

    /// Across repos, one repo's branch: its pull request (open, view, push to) and Rename Branch… before it opens.
    private static func repoItems(_ session: Session, _ head: SessionBranch, _ model: SessionsModel, free: Bool)
        -> [CoreDropdownItem]
    {
        guard let repo = head.repo else { return [] }
        let id = "\(repo) \(head.name)"
        if let url = head.prUrl.flatMap(URL.init(string:)) {
            let view = CoreDropdownItem(
                "View Pull Request in \(repo)", id: "view \(id)", symbol: "arrow.up.right.square"
            ) { NSWorkspace.shared.open(url) }
            let edit = CoreDropdownItem("Edit Pull Request in \(repo)…", id: "edit \(id)", symbol: "pencil") {
                model.askPullRequest(session.id, repo: repo, branch: head.name, kind: .edit)
            }
            if !free || !model.needsPush(session.id) { return [view, edit] }
            return [
                view, edit,
                CoreDropdownItem(
                    "Push New Changes in \(repo)", id: "push \(id)", symbol: "arrow.up.circle",
                    enabled: model.pushing == nil
                ) {
                    Task { await model.openPullRequest(session.id, repo: repo, branch: head.name, update: true) }
                },
            ]
        }
        guard free else { return [] }
        return [
            CoreDropdownItem(
                "Open Pull Request in \(repo)…", id: "open \(id)", symbol: "arrow.triangle.pull",
                enabled: model.pushing == nil
            ) {
                model.askPullRequest(session.id, repo: repo, branch: head.name)
            },
            CoreDropdownItem("Rename Branch in \(repo)…", id: "rename \(id)", symbol: "character.cursor.ibeam") {
                model.selection = session.id
                model.namingRepo = repo
                model.naming = session.id
            },
        ]
    }

    /// The other branches it made: each is its own change, with its own pull request.
    private static func otherBranches(_ session: Session, _ model: SessionsModel) -> [CoreDropdownItem] {
        let free = session.canOpenPullRequest
        let heads = session.repoHeads
        let across = session.spansRepos
        return (session.branches ?? []).filter { branch in
            across
                ? !heads.contains { $0.name == branch.name && $0.repo == branch.repo } : branch.name != session.branch
        }
        .compactMap { other in
            // Two repos can hold a branch of one name: the repo keeps their items apart.
            let id = "\(other.repo ?? "") \(other.name)"
            if let url = other.prUrl.flatMap(URL.init(string:)) {
                return CoreDropdownItem(
                    "View Pull Request for \(other.name)", id: "view \(id)", symbol: "arrow.up.right.square"
                ) { NSWorkspace.shared.open(url) }
            }
            guard free else { return nil }
            return CoreDropdownItem(
                "Open Pull Request for \(other.name)…", id: "open \(id)", symbol: "arrow.triangle.pull",
                enabled: model.pushing == nil
            ) {
                model.askPullRequest(session.id, repo: across ? other.repo : nil, branch: other.name)
            }
        }
    }

    /// Its task again somewhere else: on another machine that has its agent, or with another agent on its machine.
    /// Not while it works: Stop comes first.
    static func elsewhere(_ session: Session, _ model: SessionsModel) -> [CoreDropdownItem] {
        guard !session.state.isRunning else { return [] }
        return RunPlace.all(for: session, in: model.stores).map { place in
            CoreDropdownItem(place.title, id: "again \(place.id)", symbol: place.symbol) {
                Task { await model.runAgain(session.id, at: place) }
            }
        }
    }

    /// Archive or Unarchive, then Delete or End AI Session.
    private static func keeping(_ session: Session, _ model: SessionsModel) -> [CoreDropdownItem] {
        let archive =
            session.archived == true
            ? CoreDropdownItem("Unarchive", symbol: "tray.and.arrow.up") {
                Task { await model.archive(session.id, false) }
            }
            : CoreDropdownItem("Archive", symbol: "archivebox") { Task { await model.archive(session.id) } }
        let end =
            session.state.isOver
            ? CoreDropdownItem("Delete", symbol: "trash", destructive: true) { Task { await model.delete(session.id) } }
            : CoreDropdownItem("End AI Session", symbol: "xmark.square", destructive: true) {
                Task { await model.end(session.id) }
            }
        return [archive, end]
    }
}
