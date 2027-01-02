import AinkradKit
import Foundation

/// Another place a session's task can start again: its agent on another machine, or another agent on its own
/// machine. The way on when the place was the problem (a machine without a tool, an account at its limit), which
/// meant a new session and the task typed again (2027-01-01 walk).
struct RunPlace: Equatable, Identifiable {
    let runner: String
    let agent: String
    /// "Run Again on studio-mac", "Run Again with Codex".
    let title: String
    let symbol: String
    var id: String { "\(runner) \(agent)" }

    /// The places ready now, as Core would allow a start: the machines online that have the session's agent ready,
    /// then the other agents ready on its own machine.
    @MainActor static func all(for session: Session, in stores: CoreStores) -> [RunPlace] {
        let accounts = stores.logins.records.map(LoginAccount.init)
        let ready = { (machine: Runner) in MachineFacts.agents(machine, accounts: accounts).filter(\.ready) }
        let online = stores.runners.records.filter(\.online)
        let machines = online.filter { machine in
            machine.id != session.runnerId && ready(machine).contains { $0.id == session.agent }
        }
        let agents = (online.first { $0.id == session.runnerId }.map(ready) ?? []).filter { $0.id != session.agent }
        return machines.map {
            RunPlace(runner: $0.id, agent: session.agent, title: "Run Again on \($0.name)", symbol: "desktopcomputer")
        }
            + agents.map {
                RunPlace(runner: session.runnerId, agent: $0.id, title: "Run Again with \($0.name)", symbol: "sparkle")
            }
    }
}

extension SessionsModel {
    /// Starts a new session with `text` as `session`'s message, at `place` (its own agent and machine without one),
    /// started as Settings say, and opens it. False when it didn't start.
    func startAgain(_ session: Session, _ text: String, at place: RunPlace? = nil) async -> Bool {
        let body = Operations.CreateSession.Input.Body.JsonPayload.again(
            session, text, agent: place?.agent, runner: place?.runner, defaults: defaults, in: stores)
        return await send { core throws(CoreError) in
            let again = try await core.call { try await $0.createSession(body: .json(body)).created.body.json }
            self.stores.sessions.upsert(again)
            self.noteSent(text, to: again.id)
            self.selection = again.id
        }
    }

    /// Starts a session's task again at `place`: its first message, in a new session. One that failed is put away,
    /// as Try Again does; one still at work is stopped, so the task doesn't run twice; any other stays as it is, to
    /// look at or to end.
    func runAgain(_ id: String, at place: RunPlace) async {
        guard let session = stores.sessions[id] else { return }
        guard let text = session.prompt, !text.isEmpty else {
            problem = "There's no task to run again. Start a new AI Session."
            return
        }
        let first = stores.histories[id]?.items.first { if case .user = $0.content { true } else { false } }
        guard first.flatMap({ stores.histories[id]?.attachments[$0.id] }) == nil else {
            problem = "That task's images and files weren't kept. Start a new AI Session with them attached."
            return
        }
        // Stopped only after the new one started: a refused start leaves the old one running.
        guard await startAgain(session, text, at: place) else { return }
        if session.state == .failed {
            await edit(id, .init(archived: true))
        } else if stores.sessions[id]?.state.isBusy == true {
            await stop(id)
        }
    }
}
