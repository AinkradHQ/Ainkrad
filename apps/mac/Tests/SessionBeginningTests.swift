import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// What the list and a thread say about a session before its agent has said anything of its own.
struct SessionBeginningTests {
    @MainActor @Test func sessionsWithOneTitleAreToldApartByTheirAgent() {
        let stores = CoreStores()
        var put = session("c", "p1", .ended)
        put.archived = true
        stores.sessions.load([session("a", "p1", .working), session("b", "p1", .working), put])
        let model = SessionsModel(stores: stores) { nil }
        #expect(model.sharesTitle(session("a", "p1", .working)), "the helper gives every session one title")
        stores.sessions.load([session("a", "p1", .working), put])
        #expect(!model.sharesTitle(session("a", "p1", .working)), "not with one that is put away")
    }

    /// A session this window didn't start (a project's page, another device) still shows what was asked while it
    /// starts: its own first prompt, until the thread has it.
    @MainActor @Test func aStartingSessionShowsItsFirstPromptUntilTheThreadHasIt() throws {
        let stores = CoreStores()
        var starting = session("a", "p1", .starting)
        starting.prompt = "Fix the login redirect"
        var failed = session("f", "p1", .failed)
        failed.prompt = "Never seen by the agent"
        stores.sessions.load([starting, failed])
        let model = SessionsModel(stores: stores) { nil }
        // Not before its history is read: an old session's thread has the prompt already.
        #expect(model.waiting("a").isEmpty)
        stores.histories.load("a", rows: [])
        stores.histories.load("f", rows: [])
        #expect(model.waiting("a").map(\.text) == ["Fix the login redirect"])
        #expect(model.waiting("f").isEmpty)
        let row = #"{"seq":1,"at":"2027-01-01T10:00:00Z","kind":"user","data":{"text":"Fix the login redirect"}}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        stores.histories.load("a", rows: [try decoder.decode(SessionUpdateRow.self, from: Data(row.utf8))])
        #expect(model.waiting("a").isEmpty)
    }

    private func session(_ id: String, _ project: String, _ state: Components.Schemas.SessionState) -> Session {
        let at = Date(timeIntervalSince1970: 1_797_087_600)
        return Session(
            id: id, projectId: project, runnerId: "r", agent: "claude", title: "Task", state: state, branch: "b",
            branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil,
            archived: false, createdAt: at, updatedAt: at)
    }
}
