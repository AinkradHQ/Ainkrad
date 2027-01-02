import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// The app menus' items: on only when their app is in front and there is something to act on.
@MainActor
struct MenuCommandsTests: BrainFixtures {
    @Test func theSessionMenuOffersWhatTheOpenSessionsMenuDoes() {
        let scratch = Scratch()
        let stores = CoreStores()
        stores.sessions.upsert(
            Session(
                id: "s1", projectId: "p1", runnerId: "m1", agent: "claude", title: "Fix the login", state: .working,
                branch: nil, branches: [], mode: nil, pendingAsk: nil,
                usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: now,
                updatedAt: now))
        let sessions = SessionsModel(stores: stores, defaults: scratch.defaults, remembers: false) { nil }
        sessions.selection = "s1"
        let front = SessionMenuState(sessions, inFront: true)
        #expect(front.session == "s1" && front.working && !front.canRetry)
        let detail = SessionMenuDetail(sessions, inFront: true)
        #expect(detail.actions.contains { $0.title == "Stop" && $0.enabled })
        #expect(!detail.canNext && !detail.canPrevious, "one session: nowhere to go")
        #expect(SessionMenuState(sessions, inFront: false).session == nil)
        #expect(SessionMenuDetail(sessions, inFront: false).actions.isEmpty)
    }

    @Test func theMemoryItemsActOnTheSelectedMemoryOfTheBrainInFront() {
        let model = BrainModel(stores: stores(memories: memories)) { nil }
        model.selection = "e1"
        #expect(BrainMenuState(model, inFront: true).memory == "e1")
        #expect(!BrainMenuState(model, inFront: true).canConfirm)
        #expect(BrainMenuState(model, inFront: false).memory == nil)
    }
}
