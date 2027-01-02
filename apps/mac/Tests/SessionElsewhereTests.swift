import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// A session's task can start again where it is ready to: its agent on another machine, another agent on its own.
@MainActor struct SessionElsewhereTests {
    @Test func aTaskCanRunAgainOnAnotherMachineOrWithAnotherAgent() {
        func machine(_ id: String, online: Bool = true, _ agents: [(id: String, ready: Bool)]) -> Runner {
            Runner(
                id: id, name: id, platform: "x", online: online,
                agents: agents.map { .init(id: $0.id, name: $0.id.capitalized, ready: $0.ready) }, version: nil,
                lastSeenAt: nil)
        }
        let stores = CoreStores()
        stores.runners.load([
            machine("server", [("opencode", true), ("claude", true), ("codex", false)]),
            machine("laptop", [("opencode", true)]), machine("asleep", online: false, [("opencode", true)]),
            machine("spare", [("claude", true)]),
        ])
        let at = Date(timeIntervalSince1970: 1_797_087_600)
        let session = Session(
            id: "a", projectId: "p1", runnerId: "server", agent: "opencode", title: "Task", state: .failed,
            branch: nil, branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil),
            error: nil, archived: false, createdAt: at, updatedAt: at)
        let places = RunPlace.all(for: session, in: stores)
        // Not a machine that is offline or lacks the agent, not an agent that isn't ready, not where it already is.
        #expect(places.map(\.title) == ["Run Again on laptop", "Run Again with Claude"])
        #expect(places.map(\.runner) == ["laptop", "server"] && places.map(\.agent) == ["opencode", "claude"])
    }
}
