import AinkradKit
import AinkradUI
import Foundation
import Observation

extension TerminalsModel {
    // MARK: An AI Session's Terminal tab

    /// The AI Session's terminal: its running one, else the last that ended (its Ended bar offers Restart).
    func sessionTerminal(_ session: Session) -> TerminalItem? {
        let own = items.filter { $0.folder.sessionID == session.id }
        return own.first { !$0.state.isEnded } ?? own.max { $0.startedAt < $1.startedAt }
    }

    /// The grid the side panel's screen will fit; before it has shown, the panel's usual size.
    var panelOpeningSize: (cols: Int, rows: Int) {
        guard panelWell.width > 0 else { return TerminalMetrics.panelSize }
        return grid(fitting: panelWell) ?? TerminalMetrics.panelSize
    }

    /// Some window's Terminals has this one on screen: the side panel leaves it there, so it takes that window's size.
    func shows(_ id: String) -> Bool { shells.shows(id) }

    /// The first time the tab shows with no terminal at all (and its machine online), one is made in the AI Session's
    /// worktree, in its first repo, sized for the panel. Once per session, unless that one is deleted. A closed panel
    /// opens none: its view, still leaving, asked again once its idle shell was ended and removed (2027-01-02 walk).
    func openForPanel(_ session: Session) async {
        guard loaded, !panelClosed, sessionTerminal(session) == nil, !askedPanel.contains(session.id),
            machine(session.runnerId)?.online == true
        else { return }
        askedPanel.insert(session.id)
        makingPanel.insert(session.id)
        defer { makingPanel.remove(session.id) }
        let made = await create(
            on: session.runnerId, folder: .init(kind: .session, id: session.id, repo: session.repoNames.first),
            opens: false, size: panelOpeningSize,
            failure: "Unable to open the AI Session’s terminal."
        ).value
        guard let made else {
            askedPanel.remove(session.id)
            return
        }
        startedForPanel(made)
    }

    /// A shell made for the side panel is its own until the panel closes; one that arrives after it closed ends now.
    private func startedForPanel(_ id: String) {
        shells.started.insert(id)
        shells.hold(id, by: self)
        if panelClosed { endReleasedShells() }
    }

    /// The side panel closed: a shell a side panel started ends if it is idle, else it moves to Terminals. One that
    /// Terminals or another window's panel has stays as it is.
    func closePanel() {
        panelClosed = true
        endReleasedShells()
    }

    private func endReleasedShells() {
        for id in shells.release(self) where item(id)?.state.isEnded != true {
            drop(id, from: .panel)
            endIfIdle(id)
        }
    }

    /// Only the machine knows, now, whether the shell is idle: it ends it or says it kept it. No answer keeps it too.
    private func endIfIdle(_ id: String) {
        guard let core = connected() else { return keepInTerminals(id) }
        Task {
            let answer = try? await core.call {
                try await $0.endIdleTerminal(path: .init(id: id)).ok.body.json
            }
            guard answer?.state == .ended else { return keepInTerminals(id) }
            do throws(CoreError) {
                // Removed too, so the panel starts a fresh one next time.
                _ = try await core.call { try await $0.deleteTerminal(path: .init(id: id)) }
                showToast(ToastItem("Terminal ended with the side panel"))
            } catch {
                showToast(ToastItem("Ended with the side panel, but not removed. \(error.line)", kind: .error))
            }
        }
    }

    private func keepInTerminals(_ id: String) {
        shells.poppedOut.insert(id)
        showToast(ToastItem("Its terminal may still be in use, so it moved to Terminals."))
    }

    /// Restart from the panel: a new terminal in the same folder; the panel picks it up, Terminals doesn't open it.
    func restartInPanel(_ id: String) {
        guard let t = stores.terminals[id] else { return }
        create(on: t.runnerId, folder: t.folder, title: t.title, opens: false, size: panelOpeningSize) {
            [weak self] made in
            self?.drop(id, from: .panel)
            self?.remove(id, undo: false)
            self?.startedForPanel(made)
        }
    }

    /// Pop Out: the terminal moves to Terminals (in Focus when asked); it keeps running in the AI Session's folder,
    /// and no panel takes it back.
    func popOut(_ id: String, focus inFocus: Bool) {
        drop(id, from: .panel)
        shells.poppedOut.insert(id)
        shells.started.remove(id)
        if let openInTerminals {
            openInTerminals(id, inFocus)
        } else {
            open(id, fromList: false)
            if inFocus, !focus { setFocus(true) }
            showApp()
        }
        showToast(ToastItem("Moved to Terminals. It keeps running in the AI Session’s folder."))
    }
}

/// Who a shell belongs to, shared by every window's Terminals model, so one window never ends what another has.
@MainActor @Observable
final class PanelShells {
    /// Started by a side panel and still its to end. Opening one in Terminals makes it the person's for good.
    var started: Set<String> = []
    /// Moved to Terminals: no side panel takes them back.
    var poppedOut: Set<String> = []
    /// What each window's side panel has taken up, and what each window's Terminals has on screen.
    private var held: [ObjectIdentifier: Set<String>] = [:]
    private var shown: [ObjectIdentifier: Set<String>] = [:]

    func hold(_ id: String, by panel: AnyObject) { held[ObjectIdentifier(panel), default: []].insert(id) }

    func show(_ ids: Set<String>, in window: AnyObject) {
        shown[ObjectIdentifier(window)] = ids
        started.subtract(ids)
    }

    func shows(_ id: String) -> Bool { shown.values.contains { $0.contains(id) } }

    /// This panel closed: the shells started by a panel that no other panel has, which are now to be ended.
    func release(_ panel: AnyObject) -> [String] {
        let mine = held.removeValue(forKey: ObjectIdentifier(panel)) ?? []
        let free = mine.filter { id in
            started.contains(id) && !shows(id) && !held.values.contains { $0.contains(id) }
        }
        started.subtract(free)
        return free.sorted()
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
        // What each running one uses: a test run, a quiet dev server, a build, htop.
        for (id, cpu, memory, quiet) in [
            ("t1", 0, 38, 2400.0), ("t2", 1, 212, 540.0), ("t3", 187, 1460, 5.0), ("t4", 4, 9, 5.0),
        ] {
            stores.terminalLines.apply(
                .init(id: id, cpu: cpu, memoryMb: memory, outputAt: now.addingTimeInterval(-quiet)))
        }
    }
}
#endif
