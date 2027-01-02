import Foundation
import Testing

@testable import AinkradKit

/// The Brain's memories are listed in the order an AI Session is told them, and a change loads the list again.
@MainActor
struct MemoryStoreTests {
    private func memory(
        _ id: String, _ kind: Components.Schemas.MemoryKind, project: String? = nil, minute: Double = 0
    ) -> BrainMemory {
        let at = Date(timeIntervalSince1970: 1_800_000_000 + minute * 60)
        return BrainMemory(
            id: id, kind: kind, body: id, projectId: project, via: .app, given: 0, confirmed: 0, createdAt: at,
            updatedAt: at)
    }

    @Test func memoriesAreListedAsASessionIsToldThem() {
        let stores = CoreStores()
        stores.memories.load([
            memory("project fact", .fact, project: "prj_1"),
            memory("older rule", .rule, minute: 1),
            memory("project rule", .rule, project: "prj_1"),
            memory("preference", .preference, minute: 3),
            memory("newer rule", .rule, minute: 2),
        ])
        #expect(
            stores.memories.records.map(\.id) == [
                "newer rule", "older rule", "preference", "project rule", "project fact",
            ])
    }

    @Test func aPromptFindsTheMemorySavedFromIt() {
        let stores = CoreStores()
        var said = memory("said", .rule)
        said.source = .init(sessionId: "ses_1", sessionTitle: "Importer", seq: 5)
        stores.memories.load([said, memory("typed in the app", .rule)])
        #expect(stores.memory(savedFrom: 5, in: "ses_1")?.id == "said")
        #expect(stores.memory(savedFrom: 5, in: "ses_2") == nil)
        #expect(stores.memory(savedFrom: 7, in: "ses_1") == nil)
    }

    @Test func aChangedMemoryOrSuggestionLoadsItsListAgain() {
        #expect(CoreStores.Part.reloaded(by: "memory.changed") == [.memories])
        #expect(CoreStores.Part.reloaded(by: "memory.used") == [.memories])
        #expect(CoreStores.Part.reloaded(by: "suggestion.changed") == [.suggestions])
        #expect(CoreStores.Part.reloaded(by: "deciders.changed") == [.decisionModels])
    }
}
