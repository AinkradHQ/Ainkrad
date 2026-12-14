import AinkradKit
import AinkradUI
import Foundation

extension TerminalsModel {
    // MARK: An AI Session's Terminal tab

    /// The running terminal in an AI Session's folder; the first time the tab shows without one, it is made.
    func sessionTerminal(_ session: Session) -> TerminalItem? {
        let found = items.first { $0.folder.sessionID == session.id && !$0.state.isEnded }
        if found == nil, loaded, !askedPanel.contains(session.id), machine(session.runnerId)?.online == true {
            askedPanel.insert(session.id)
            createForPanel(session)
        }
        return found
    }

    func createForPanel(_ session: Session) {
        guard let core = core() else { return }
        Task {
            do throws(CoreError) {
                let made = try await core.call {
                    try await $0.createTerminal(
                        body: .json(
                            .init(
                                runnerId: session.runnerId,
                                folder: .init(kind: .session, id: session.id), cols: 80, rows: 24, title: session.title)
                        )
                    ).created.body.json
                }
                stores.terminals.upsert(made)
            } catch {
                askedPanel.remove(session.id)
                showToast(ToastItem("Unable to open the AI Session's terminal. \(error.line)", kind: .error))
            }
        }
    }

    /// Pop Out: the terminal moves to Terminals (in Focus when asked); it keeps running in the AI Session's folder.
    func popOut(_ id: String, focus inFocus: Bool) {
        drop(id, from: .panel)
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
