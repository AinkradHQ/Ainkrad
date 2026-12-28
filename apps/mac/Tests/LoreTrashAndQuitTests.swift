import AinkradKit
import AinkradUI
import Foundation
import Testing

@testable import AinkradMac

/// Saves stop for a note in Trash and go with it when deleted; a 404 for one says nothing about Core; quitting sends
/// the page's last typing and waits for the saves on their way.
@MainActor
struct LoreTrashAndQuitTests {
    private func opened(_ source: FakeLoreSource, pending: PendingStore = .memory) async -> LoreModel {
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: pending)
        model.saver.settle = .milliseconds(20)
        model.saver.retryEvery = .milliseconds(40)
        model.start()
        await until { model.currentID == "today" }
        model.open("rel")
        await until { model.currentID == "rel" }
        return model
    }

    private func saves(_ source: FakeLoreSource, _ id: String) -> Int {
        source.asked.filter { $0.hasPrefix("save \(id)") }.count
    }

    /// Offline, then Trash: the retries stop. Restored, the kept text goes again.
    @Test func aNoteInTrashTakesNoMoreSavesUntilRestored() async {
        let source = FakeLoreSource()
        source.saves = [.fail(.unreachable), .fail(.unreachable), .fail(.unreachable)]
        let model = await opened(source)
        model.edit(model.text + "\nKept")
        model.flush()
        #expect(await until { model.saver.states["rel"] == .offline })
        // The trash's own flush answers offline too; the trash itself goes through.
        model.trashNote("rel")
        #expect(await until { source.asked.contains("trash rel") })
        let asked = saves(source, "rel")
        try? await Task.sleep(for: .milliseconds(200))
        #expect(saves(source, "rel") == asked, "no retry for a note in Trash")
        model.saver.flushAll()
        #expect(saves(source, "rel") == asked)
        source.saves = []
        model.restore("rel")
        #expect(await until { source.saved.contains { $0.id == "rel" && $0.body.hasSuffix("\nKept") } })
    }

    /// Deleted for good: its kept text goes too (on disk), and a late 404 for it never says the Core predates Lore.
    @Test func deletingForeverDropsTheKeptText() async {
        let scratch = Scratch()
        let pending = PendingStore(folder: scratch.folder)
        let source = FakeLoreSource()
        source.saves = [.fail(.unreachable), .fail(.unreachable)]
        let model = await opened(source, pending: pending)
        model.edit(model.text + "\nGone")
        model.flush()
        #expect(await until { model.saver.states["rel"] == .offline })
        model.trashNote("rel")
        #expect(await until { source.asked.contains("trash rel") })
        #expect(pending.load()["rel"] != nil)
        model.deleteForever("rel")
        #expect(await until { source.asked.contains("delete rel") })
        #expect(await until { pending.load()["rel"] == nil })
        #expect(model.saver.pending["rel"] == nil && model.saver.states["rel"] == nil)
        #expect(!model.coreLacksLore && model.saver.problems["rel"] == nil)
    }

    /// Empty Trash drops every trashed note's kept text.
    @Test func emptyingTrashDropsTheKeptText() async {
        let source = FakeLoreSource()
        source.saves = [.fail(.unreachable), .fail(.unreachable)]
        let model = await opened(source)
        model.edit(model.text + "\nGone too")
        model.flush()
        #expect(await until { model.saver.states["rel"] == .offline })
        model.trashNote("rel")
        #expect(await until { source.asked.contains("trash rel") })
        await until { model.trash.contains { $0.id == "rel" } }
        model.emptyTrash()
        #expect(await until { source.asked.contains("empty") })
        #expect(await until { model.saver.pending["rel"] == nil })
    }

    /// A save answered 404 after its note went to Trash: no problem shown, nothing about this Core.
    @Test func a404ForATrashedNoteSaysNothing() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        source.saves = [.hold(then: .fail(.unexpected(status: 404)))]
        model.edit(model.text + "\nx")
        model.flush()
        #expect(await until { !source.held.isEmpty })
        model.saver.park("rel")
        source.release()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.saver.problems["rel"] == nil && model.saver.states["rel"] != .failed)
        #expect(!model.coreLacksLore)
    }

    /// Quitting within the page's 250 ms: what it still holds is saved, and the quit waits for Core's answer.
    @Test func quittingSavesWhatThePageStillHolds() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        let typed = model.text + "\nTyped right before quitting"
        source.saves = [.hold(then: nil)]
        let done = Task { await model.saveBeforeQuit { typed } }
        #expect(await until { !source.held.isEmpty })
        #expect(source.held.first?.body == typed)
        source.release()
        await done.value
        #expect(source.saved.contains { $0.id == "rel" && $0.body == typed })
        #expect(model.saver.pending.isEmpty)
    }

    /// Waiting for a note's save is a continuation: it returns once the save (and any after it) has landed.
    @Test func flushAndWaitReturnsWhenTheSaveLands() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        source.saves = [.hold(then: nil)]
        model.edit(model.text + "\nWait for me")
        var finished = false
        let wait = Task {
            await model.saver.flushAndWait("rel")
            finished = true
        }
        #expect(await until { !source.held.isEmpty })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!finished)
        source.release()
        await wait.value
        #expect(finished && !model.saver.isSending("rel"))
    }
}
