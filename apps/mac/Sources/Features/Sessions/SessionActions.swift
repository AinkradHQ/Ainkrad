import AinkradKit
import AinkradUI
import AppKit

/// What can be done to a session: the header's ••• menu and its row's right-click menu.
@MainActor
enum SessionActions {
    /// Only what applies now: a menu hides the rest rather than greying it out.
    static func items(_ session: Session, _ model: SessionsModel) -> [CoreDropdownItem] {
        work(session, model) + pullRequests(session, model) + otherBranches(session, model) + keeping(session, model)
    }

    /// Stop, Review Changes, Rename… and Copy Branch Name.
    private static func work(_ session: Session, _ model: SessionsModel) -> [CoreDropdownItem] {
        var items: [CoreDropdownItem] = []
        if session.state.isRunning {
            items.append(CoreDropdownItem("Stop", symbol: "stop") { Task { await model.stop(session.id) } })
        }
        if session.state != .starting {
            items.append(
                CoreDropdownItem("Review Changes", symbol: "plusminus") {
                    model.selection = session.id
                    model.open(.changes)
                })
        }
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

    /// The pull request of the branch it is on: open it, view it and push to it, and rename the branch before it opens.
    private static func pullRequests(_ session: Session, _ model: SessionsModel) -> [CoreDropdownItem] {
        guard session.canOpenPullRequest else { return [] }
        var items: [CoreDropdownItem] = []
        let changed = model.changeCounts(session.id) != nil
        let url = session.pullRequest(session.branch)
        if changed {
            if let url {
                items.append(
                    CoreDropdownItem("View Pull Request", symbol: "arrow.up.right.square") {
                        NSWorkspace.shared.open(url)
                    })
                // A turn after the pull request opened leaves its changes here until they are pushed.
                items.append(
                    CoreDropdownItem("Push New Changes", symbol: "arrow.up.circle", enabled: model.pushing == nil) {
                        Task { await model.openPullRequest(session.id, update: true) }
                    })
            } else {
                items.append(
                    CoreDropdownItem("Open Pull Request", symbol: "arrow.triangle.pull", enabled: model.pushing == nil)
                    {
                        Task { await model.openPullRequest(session.id) }
                    })
            }
        }
        // Its name can change until its pull request opens.
        if url == nil, session.branch != nil || changed {
            items.append(
                CoreDropdownItem("Rename Branch…", symbol: "character.cursor.ibeam") {
                    model.selection = session.id
                    model.naming = session.id
                })
        }
        return items
    }

    /// The other branches it made: each is its own change, with its own pull request.
    private static func otherBranches(_ session: Session, _ model: SessionsModel) -> [CoreDropdownItem] {
        guard session.canOpenPullRequest else { return [] }
        return (session.branches ?? []).filter { $0.name != session.branch }.map { other in
            if let url = other.prUrl.flatMap(URL.init(string:)) {
                CoreDropdownItem("View Pull Request for \(other.name)", symbol: "arrow.up.right.square") {
                    NSWorkspace.shared.open(url)
                }
            } else {
                CoreDropdownItem(
                    "Open Pull Request for \(other.name)", symbol: "arrow.triangle.pull", enabled: model.pushing == nil
                ) {
                    Task { await model.openPullRequest(session.id, branch: other.name) }
                }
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
