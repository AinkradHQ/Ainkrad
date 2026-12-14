import Foundation
import Observation
import Testing
import os

@testable import AinkradKit

/// A store follows Core whatever order REST and the stream deliver in: the newer version of a record always wins, and
/// a deleted record stays deleted.
@MainActor
struct LiveStoreTests {
    @Test func eventsAddAndUpdateRecordsInOrder() throws {
        let store = LiveStore(rules(rest: []))
        store.apply(try event("project.created", project("prj_2", "Nimbus", at: 1)))
        store.apply(try event("project.created", project("prj_1", "Orbit", at: 1)))
        store.apply(try event("project.updated", project("prj_1", "Atlas", at: 2)))
        #expect(store.records.map(\.name) == ["Atlas", "Nimbus"])
    }

    @Test func anUnchangedCopyRedrawsNothing() throws {
        let store = LiveStore(rules(rest: []))
        store.apply(try event("project.created", project("prj_1", "Orbit", at: 1)))
        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.records
        } onChange: {
            changed.withLock { $0 = true }
        }
        store.apply(try event("project.updated", project("prj_1", "Orbit", at: 1)))
        #expect(!changed.withLock { $0 })
        store.apply(try event("project.updated", project("prj_1", "Atlas", at: 2)))
        #expect(changed.withLock { $0 })
        #expect(store.records.map(\.name) == ["Atlas"])
    }

    @Test func anUpsertThatChangesTheOrderResorts() throws {
        let store = LiveStore(rules(rest: []))
        store.upsert(project("prj_1", "Atlas", at: 1))
        store.upsert(project("prj_2", "Nimbus", at: 1))
        store.upsert(project("prj_1", "Zeta", at: 2))
        #expect(store.records.map(\.name) == ["Nimbus", "Zeta"])
    }

    @Test func anOlderVersionNeverReplacesANewerOne() throws {
        let store = LiveStore(rules(rest: []))
        store.apply(try event("project.updated", project("prj_1", "New", at: 5)))
        store.apply(try event("project.updated", project("prj_1", "Old", at: 3)))
        #expect(store["prj_1"]?.name == "New")
    }

    @Test func aStaleRestPageKeepsWhatTheStreamAlreadyDelivered() async throws {
        let store = LiveStore(rules(rest: [project("prj_1", "Stale", at: 1), project("prj_2", "Only in REST", at: 1)]))
        store.apply(try event("project.updated", project("prj_1", "Fresh", at: 4)))
        try await store.reload(using: connection)
        #expect(store.loaded)
        #expect(store.records.map(\.name) == ["Fresh", "Only in REST"])
    }

    @Test func aDeletedRecordDoesNotComeBack() async throws {
        let store = LiveStore(rules(rest: [project("prj_1", "Gone", at: 1)]))
        store.apply(try event("project.deleted", project("prj_1", "Gone", at: 2), at: 2))
        try await store.reload(using: connection)
        store.apply(try event("project.updated", project("prj_1", "Gone", at: 1)))
        #expect(store.records.isEmpty)
    }

    @Test func otherKindsAndUnreadablePayloadsAreIgnored() throws {
        let store = LiveStore(rules(rest: []))
        store.apply(try event("session.updated", project("prj_1", "Wrong store", at: 1)))
        store.apply(
            try Event(
                json: Data(
                    #"{"seq":1,"at":"2026-12-04T10:00:00Z","kind":"project.created","subject":"x","data":{"id":1}}"#
                        .utf8)))
        #expect(store.records.isEmpty)
        #expect(!store.loaded)
    }

    @Test func aRevokedDeviceLeavesTheMachines() throws {
        let store = LiveStore(.runners)
        store.load([
            Runner(
                id: "dev_1", name: "build-box", platform: "linux-x86_64", online: true, agents: [], version: nil,
                lastSeenAt: nil)
        ])
        let envelope =
            #"{"seq":2,"at":"2026-12-04T10:00:00Z","kind":"device.revoked","subject":"dev_1","data":{"id":"dev_1"}}"#
        store.apply(try Event(json: Data(envelope.utf8)))
        #expect(store.records.isEmpty)
    }

    // MARK: Helpers

    private let connection = CoreConnection(endpoint: try! CoreEndpoint("https://core.test"), token: "test")

    private func rules(rest: [Project]) -> LiveStore<Project>.Rules {
        .init(
            load: { _ throws(CoreError) in rest },
            upserts: ["project.created", "project.updated"],
            removes: ["project.deleted"],
            version: \.updatedAt,
            order: { $0.name < $1.name })
    }

    private func project(_ id: String, _ name: String, at minute: Int) -> Project {
        let at = Date(timeIntervalSince1970: 1_800_000_000 + Double(minute) * 60)
        return Project(
            id: id, name: name, repoUrl: nil, defaultBranch: nil, runnerId: nil, createdAt: at, updatedAt: at)
    }

    private func event(_ kind: String, _ project: Project, at minute: Int = 0) throws -> Event {
        let data = try JSONSerialization.jsonObject(with: try CoreJSON.encoder().encode(project))
        let at = Date(timeIntervalSince1970: 1_800_000_000 + Double(minute) * 60)
        let envelope: [String: Any] = [
            "seq": 1, "at": ISO8601DateFormatter().string(from: at), "kind": kind, "subject": project.id, "data": data,
        ]
        return try Event(json: try JSONSerialization.data(withJSONObject: envelope))
    }
}

/// Agent accounts: by agent, then priority; an edit made here reorders at once until Core answers.
@MainActor
struct LoginStoreTests {
    @Test func accountsSortByAgentThenPriority() {
        let store = LiveStore(.logins)
        store.load([login("b", "codex", 1), login("c", "claude", 2), login("a", "claude", 1)])
        #expect(store.records.map(\.id) == ["a", "c", "b"])
        store.edit("c") { $0.priority = 0 }
        #expect(store.records.map(\.id) == ["c", "a", "b"])
    }

    private func login(_ id: String, _ agent: String, _ priority: Int) -> Login {
        Login(
            id: id, agent: agent, label: id, priority: priority, state: .ready, kind: .subscription, version: 1,
            updatedAt: Date(timeIntervalSince1970: 0), updatedBy: "dev")
    }
}
