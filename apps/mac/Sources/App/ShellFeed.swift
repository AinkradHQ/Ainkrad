import AinkradKit
import Foundation
import Observation

/// Keeps the shell's live lists (the bell, the running menu, the launcher, the machine count) in step with Core's
/// stores: it reads them under observation and writes again whenever any of them changes.
@MainActor
final class ShellFeed {
    private let shell: ShellModel
    private let stores: CoreStores

    init(shell: ShellModel, stores: CoreStores) {
        self.shell = shell
        self.stores = stores
    }

    /// Starts following the stores; call once.
    func start() {
        withObservationTracking {
            write()
        } onChange: { [weak self] in
            // Fires once, before the change lands: read again after it, and watch again.
            Task { @MainActor in self?.start() }
        }
    }

    private func write() {
        guard stores.sessions.loaded else { return }
        let sessions = stores.sessions.records
        // Then the pull requests whose checks failed or hang: nothing said so while one hung for an hour (2027-01-01).
        let checks = sessions.filter { $0.archived != true && !$0.needsYou && $0.checked()?.words.wantsALook == true }
        // Then the decisions that wait: a start held for one only looked slow, with "Nothing needs you" on the bell
        // (2027-01-01 walk). A permission request is its session's row above.
        let decisions = stores.decisions.records
            .filter { $0.open && $0.kind != DecisionWords.permission && DecisionWords.shows($0, in: stores) }
            .sorted { $0.at < $1.at }
        shell.asks =
            sessions.filter(\.needsYou).map { session in
                // A request that can be answered right there shows all of what it would run.
                let whole = session.askOnTheBell
                var row = item(session, title: whole ?? session.needLine ?? session.title)
                row.request = whole == nil ? nil : session.pendingAsk?.askId
                return row
            } + checks.map { item($0, title: "\($0.checksLabel() ?? ""): \($0.title)") } + decisions.map { item($0) }
        shell.ready = sessions.count { $0.archived != true && $0.phase == .ready }
        // Waiting on you is still running: the bar said "No AI Sessions running" beside "1 needs you" (2026-12-25 walk).
        shell.running = sessions.filter { $0.state.isRunning || $0.state == .asking }.map { item($0, title: $0.title) }
        shell.projects = stores.projects.records.map {
            ShellItem(id: $0.id, title: $0.name, detail: $0.repoUrl ?? "No repository")
        }
        shell.hosts = stores.hosts.records.map {
            // The address as every Hosts screen writes it: its port, an IPv6 host bracketed.
            ShellItem(id: $0.id, title: $0.name, detail: HostWords.target(HostItem($0).fields))
        }
        shell.machinesTotal = stores.runners.records.count
        shell.machinesOnline = stores.runners.records.count(where: \.online)
    }

    /// A waiting decision's question, over where its AI Session is, as Decisions words both.
    private func item(_ decision: CoreDecision) -> ShellItem {
        ShellItem(
            id: "decision \(decision.id)",
            title: DecisionWords.question(decision, subject: stores.subject(of: decision)),
            detail: stores.context(of: decision), decision: decision.id)
    }

    /// "Orbit · Claude Code · studio-mac" under the title. A session held for the person's answer has no machine
    /// yet: the one on it is only Ainkrad's pick.
    private func item(_ session: Session, title: String) -> ShellItem {
        let detail = [
            stores.projects[session.projectId]?.name,
            stores.agentName(session),
            stores.held(session.id) ? nil : stores.runners[session.runnerId]?.name,
        ]
        return ShellItem(id: session.id, title: title, detail: detail.compactMap { $0 }.joined(separator: " · "))
    }
}
