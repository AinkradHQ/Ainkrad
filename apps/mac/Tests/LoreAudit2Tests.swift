import AinkradKit
import AinkradUI
import Foundation
import Testing

@testable import AinkradMac

/// The second Lore audit's Mac rows (2026-12-20): no Core answer cached on disk, Lore gets back on its own when Core
/// does, a Core without Lore is asked again, ⌘⌫ acts only on what is on screen, the save hover says whether it retries,
/// the shortcut sheet lists the editor's keys, Rename's selection waits for the document, the drawer lights the shelf
/// it shows, "+1 word", no Open Link, and unsaved text kept per Core.
@MainActor
struct LoreAudit2Tests {
    private func model(_ source: FakeLoreSource = FakeLoreSource(), pending: PendingStore = .memory) async -> LoreModel
    {
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: pending)
        model.start()
        await until { model.currentID != nil }
        return model
    }

    /// L-1: the cache files an older build left go; anything else in the folder stays.
    @Test func theLeftoverURLCacheIsPurged() throws {
        let scratch = Scratch()
        try FileManager.default.createDirectory(at: scratch.folder, withIntermediateDirectories: true)
        for name in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "keep.txt"] {
            try Data("x".utf8).write(to: scratch.folder.appending(path: name))
        }
        try FileManager.default.createDirectory(
            at: scratch.folder.appending(path: "fsCachedData"), withIntermediateDirectories: true)
        CachePurge.purge(scratch.folder)
        let left = try FileManager.default.contentsOfDirectory(atPath: scratch.folder.path)
        #expect(left == ["keep.txt"])
    }

    /// L-2: Core unreachable when Lore opens: no lone top bar (the offline state), and today's note once it is back.
    @Test func loreOpensTodayOnItsOwnOnceCoreIsBack() async {
        let source = FakeLoreSource()
        source.failNext = .unreachable
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        model.start()
        #expect(await until { model.todayFailed })
        #expect(model.currentID == nil && toasts.isEmpty)
        // The live link is back (LoreScreen follows `source.reachable`).
        model.recover()
        #expect(await until { model.currentID == "today" })
        #expect(!model.todayFailed)
    }

    /// L-8: reopening Lore (or Core coming back) asks again; Retry stays.
    @Test func reopeningLoreChecksForLoreAgain() async {
        let source = FakeLoreSource()
        source.failNext = .unexpected(status: 404)
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
        model.start()
        #expect(await until { model.coreLacksLore })
        // Core was updated meanwhile; Lore is opened again.
        model.start()
        #expect(await until { !model.coreLacksLore && model.currentID == "today" })
    }

    /// L-9: ⌘⌫ never moves a note out of sight to Trash.
    @Test func commandDeleteActsOnlyOnWhatIsOnScreen() async {
        let model = await model()
        model.open("rel")
        await until { model.currentID == "rel" }
        #expect(model.trashTarget == "rel")
        model.showAll()
        #expect(model.trashTarget == nil, "the open note isn't on screen in All Notes")
        model.focus("qw", true)
        #expect(model.trashTarget == "qw")
        model.focus("qw", false)
        #expect(model.trashTarget == nil)
        model.showTrash()
        model.focus("qw", true)
        #expect(model.trashTarget == nil)
    }

    /// L-25: "Couldn't save" says it retries only when it does.
    @Test func theFailedHoverMatchesWhetherLoreRetries() async {
        let source = FakeLoreSource()
        let model = await model(source)
        source.saves = [.fail(.invalid(message: "Too long.", fields: [:]))]
        model.edit(model.text + "\nx")
        model.flush()
        #expect(await until { model.save == .failed })
        #expect(!model.saveRetries)
        model.saver.retryEvery = .seconds(60)
        source.saves = [.fail(.unexpected(status: 500))]
        model.retry()
        #expect(await until { model.save == .failed && model.problem == nil })
        #expect(model.saveRetries)
    }

    /// L-27: every editor key the guide relies on is on the sheet.
    @Test func theShortcutSheetListsTheEditorsKeys() {
        let keys = LoreShortcutsSheet.groups.flatMap(\.1).map(\.0).joined(separator: " ")
        for key in ["⌘I", "⇧⌘X", "⌘E", "⇧⌘8", "⌘D", "/", "⇧↩", "⇥", "⇧⌘9", "⌥⌘C"] {
            #expect(keys.contains(key), "missing \(key)")
        }
        #expect(LoreShortcutsSheet.groups.flatMap(\.1).contains { $0.0 == "⌘K" && $0.1.hasPrefix("Link") })
    }

    /// L-28: Rename's selection goes with the note's document, however slowly it loads, and stops once typed over.
    @Test func renameSelectsTheTitleWhenTheDocumentArrives() async {
        let source = FakeLoreSource()
        let model = await model(source)
        source.holdNotes = ["qw"]
        model.rename("qw")
        #expect(await until { source.isHoldingNote("qw") })
        try? await Task.sleep(for: .milliseconds(200))
        source.releaseNote("qw")
        #expect(await until { model.currentID == "qw" })
        #expect(selectsTitle(model.afterDocument("qw")))
        #expect(model.afterDocument("today").isEmpty)
        model.edit(model.text + "!")
        #expect(model.afterDocument("qw").isEmpty)
    }

    private func selectsTitle(_ commands: [NoteEditorCommand]) -> Bool {
        guard commands.count == 1, case .selectTitle = commands[0] else { return false }
        return true
    }

    /// L-30: All Notes filtered to Daily lights the Daily row.
    @Test func theDrawerLightsTheFolderTheShelfShows() async {
        let model = await model()
        guard let daily = model.dailyFolder else {
            Issue.record("no Daily folder")
            return
        }
        model.showAll(.folder(daily.id))
        #expect(model.shelfShows(daily))
        model.showAll(.today)
        #expect(model.shelfShows(daily))
        model.place = .page
        #expect(!model.shelfShows(daily))
    }

    /// L-31.
    @Test func oneWordIsSingular() {
        let one = NoteVersion(n: 2, kind: .edited, at: .now, device: "mac", wordsAdded: 1, wordsRemoved: 0)
        #expect(LoreWords.changed(one, first: false) == "+1 word")
        var both = one
        both.wordsAdded = 3
        both.wordsRemoved = 1
        #expect(LoreWords.changed(both, first: false) == "+3, −1 word")
    }

    /// L-37.
    @Test func openLinkIsNotInTheEditorsMenu() {
        #expect(NoteWebView.browserItems.contains("WKMenuItemIdentifierOpenLink"))
    }

    /// L-38: text kept for one Core never goes to another, nor to another app copy.
    @Test func unsavedTextIsKeptPerCore() async {
        let a = PendingStore.standard(core: "http://127.0.0.1:7420", bundle: "com.ainkrad.mac")
        let b = PendingStore.standard(core: "http://10.0.0.2:7420", bundle: "com.ainkrad.mac")
        let copy = PendingStore.standard(core: "http://127.0.0.1:7420", bundle: "com.ainkrad.mac.loreaudit2")
        #expect(Set([a.folder, b.folder, copy.folder]).count == 3)
        #expect(PendingStore.standard(core: nil).folder == nil)

        let scratch = Scratch()
        let old = PendingStore(folder: scratch.folder.appending(path: "old"))
        let new = PendingStore(folder: scratch.folder.appending(path: "new"))
        old.write(.init(id: "rel", body: "for the old Core", base: 1, baseBody: "", editedAt: .now))
        let source = FakeLoreSource()
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: old)
        model.currentPending = { new }
        model.start()
        #expect(await until { model.currentID == "today" })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!source.asked.contains { $0.hasPrefix("save rel") })
        #expect(old.load()["rel"]?.body == "for the old Core", "kept for when this Mac talks to that Core again")
    }
}
