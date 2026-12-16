import AinkradKit
import AinkradUI
import Foundation

extension TerminalsModel {
    // MARK: An AI Session's Terminal tab

    /// The AI Session's terminal: its running one, else the last that ended (its Ended bar offers Restart). The first
    /// time the tab shows with none at all, one is made.
    func sessionTerminal(_ session: Session) -> TerminalItem? {
        let own = items.filter { $0.folder.sessionID == session.id }
        let found = own.first { !$0.state.isEnded } ?? own.max { $0.startedAt < $1.startedAt }
        if found == nil, loaded, !askedPanel.contains(session.id), machine(session.runnerId)?.online == true {
            askedPanel.insert(session.id)
            createForPanel(session)
        }
        return found
    }

    /// A terminal in the AI Session's worktree, in its first repo, sized for the panel.
    func createForPanel(_ session: Session) {
        guard let core = connected() else {
            askedPanel.remove(session.id)
            return
        }
        let size = TerminalMetrics.panelSize
        makingPanel.insert(session.id)
        Task {
            defer { makingPanel.remove(session.id) }
            do throws(CoreError) {
                let made = try await core.call {
                    try await $0.createTerminal(
                        body: .json(
                            .init(
                                runnerId: session.runnerId,
                                folder: .init(kind: .session, id: session.id, repo: session.repoNames.first),
                                cols: size.cols, rows: size.rows, title: session.title)
                        )
                    ).created.body.json
                }
                stores.terminals.upsert(made)
            } catch {
                askedPanel.remove(session.id)
                showToast(ToastItem("Unable to open the AI Session’s terminal. \(error.line)", kind: .error))
            }
        }
    }

    /// Restart from the panel: a new terminal in the same folder; the panel picks it up, Terminals doesn't open it.
    func restartInPanel(_ id: String) {
        guard let t = stores.terminals[id] else { return }
        create(on: t.runnerId, folder: t.folder, title: t.title, opens: false) { [weak self] _ in
            self?.drop(id, from: .panel)
            self?.remove(id, undo: false)
        }
    }

    /// Pop Out: the terminal moves to Terminals (in Focus when asked); it keeps running in the AI Session's folder,
    /// and the panel doesn't take it back.
    func popOut(_ id: String, focus inFocus: Bool) {
        drop(id, from: .panel)
        poppedOut.insert(id)
        open(id, fromList: false)
        if inFocus, !focus { setFocus(true) }
        showApp()
        showToast(ToastItem("Moved to Terminals. It keeps running in the AI Session’s folder."))
    }
}

#if DEBUG
extension TerminalsModel {
    /// Debug only (`-shellPreview`): made-up terminals on the preview machines, so the screens can be looked at without
    /// a Core. Nothing attaches (there is no Core), so the wells stay empty.
    func preview() {
        let now = Date.now
        func terminal(
            _ id: String, _ runner: String, _ title: String, _ folder: Components.Schemas.TerminalFolder,
            _ state: Terminal.StatePayload = .running, line: String, age: TimeInterval,
            reason: Terminal.ReasonPayload? = nil, code: Int? = nil
        ) -> Terminal {
            Terminal(
                id: id, runnerId: runner, folder: folder, title: title, state: state, lastLine: line, reason: reason,
                exitCode: code, createdAt: now.addingTimeInterval(-age), updatedAt: now)
        }
        stores.terminals.load([
            terminal(
                "t1", "m2", "harbor-web", .init(kind: .project, id: "p4", repo: "harbor-web"),
                line: "Tests  54 passed (54) · Duration 1.84s", age: 7200),
            terminal(
                "t2", "m2", "dev server", .init(kind: .project, id: "p4", repo: "harbor-web"),
                line: "10:39:02 [vite] hmr update /src/checkout/Summary.tsx", age: 10800),
            terminal(
                "t3", "m1", "atlas-tiles", .init(kind: .home),
                line: "Compiling tile-core v0.3.1 (crates/core)", age: 540),
            terminal(
                "t4", "m1", "htop", .init(kind: .home), line: "Load average: 2.14 1.88 1.52 · 3 running", age: 2460),
            terminal(
                "t5", "m1", "migrate", .init(kind: .home), .ended,
                line: "error: relation \"tile_cache\" already exists", age: 720, reason: .exited, code: 1),
            terminal(
                "t6", "m3", "bench", .init(kind: .home), .machineOffline,
                line: "bench 3 of 8: checkout p95 182ms", age: 3000),
        ])
    }
}
#endif
