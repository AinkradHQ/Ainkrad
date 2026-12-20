import AinkradKit
import AinkradUI
import Foundation
import Testing

@testable import AinkradMac

/// Lore's model against the made-up notes: it opens today's note, saves a moment after typing with the version it
/// edited from, says so when Core merged or both changed a line, keeps the text when offline, and its actions (Trash
/// with Undo, Move, Back, ⌘K, folders) reach the source.
@MainActor
struct LoreModelTests {
    private func model() async -> (LoreModel, FakeLoreSource) {
        let source = FakeLoreSource()
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
        model.saver.settle = .milliseconds(30)
        model.start()
        await until { model.currentID == "today" }
        return (model, source)
    }

    private func saves(_ source: FakeLoreSource) -> [String] { source.asked.filter { $0.hasPrefix("save") } }

    @Test func itOpensOnTodaysNote() async {
        let (model, _) = await model()
        #expect(model.currentID == "today" && model.place == .page)
        #expect(model.crumb.title == "Today" && model.crumb.folder == "Daily")
        #expect(model.text.hasPrefix("# \(LoreWords.todayTitle())"))
    }

    @Test func typingSavesOnceAfterThePauseWithTheBaseVersion() async {
        let (model, source) = await model()
        model.edit(model.text + "\nOne")
        model.edit(model.text + " two")
        #expect(model.save == .saving)
        #expect(await until { model.save == .saved })
        #expect(saves(source) == ["save today 3"])
        // The next save goes against the version Core answered with.
        model.edit(model.text + " three")
        model.flush()
        #expect(await until { saves(source).count == 2 })
        #expect(saves(source).last == "save today 4")
    }

    @Test func aMergeIsSaidAndTheMergedTextLands() async {
        let (model, source) = await model()
        let theirs = model.text + "\nFrom the air"
        source.saves = [
            .answer(
                .merged(
                    NoteItem(id: "today", folderID: "daily", body: theirs, version: 9, day: "today"),
                    SaveOutcome.Merge(device: "air-mac", at: .now, lines: 1, heading: "Notes", version: 8)))
        ]
        model.edit(model.text + "\nMine")
        model.flush()
        #expect(await until { model.merged != nil })
        #expect(model.merged?.device == "air-mac" && model.text == theirs && model.save == .saved)
        #expect(LoreWords.merged(model.merged!).hasPrefix("1 line in “Notes”"))
    }

    @Test func offlineKeepsTheTextAndRetrySendsIt() async {
        let (model, source) = await model()
        source.saves = [.fail(.unreachable), .fail(.invalid(message: "Too long.", fields: [:]))]
        model.edit(model.text + "\nOffline")
        model.flush()
        #expect(await until { model.save == .offline })
        #expect(model.text.hasSuffix("Offline") && model.saver.pending["today"] != nil)
        model.retry()
        #expect(await until { model.save == .failed })
        #expect(model.problem == "Too long.")
        model.retry()
        #expect(await until { model.save == .saved })
        #expect(model.saver.pending.isEmpty)
    }

    @Test func trashLeavesAtOnceAndUndoBringsItBack() async {
        let (model, source) = await model()
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.open("rel")
        await until { model.currentID == "rel" }
        model.trashNote()
        #expect(model.note("rel") == nil)
        #expect(await until { source.asked.contains("trash rel") && toast != nil })
        #expect(model.currentID == "today")
        guard case .undo(let undo)? = toast?.action else {
            Issue.record("no Undo")
            return
        }
        undo()
        #expect(await until { model.currentID == "rel" })
        #expect(model.note("rel") != nil)
    }

    /// The open note goes to Trash: the page shows the note before it in Back, and Back no longer reaches it.
    @Test func trashingTheOpenNoteOpensTheOneBeforeIt() async {
        let (model, source) = await model()
        model.open("rb")
        await until { model.currentID == "rb" }
        model.open("rel")
        await until { model.currentID == "rel" }
        model.trashNote()
        #expect(await until { model.currentID == "rb" })
        #expect(await until { source.asked.contains("trash rel") })
        #expect(!model.canGoForward && model.text == model.note("rb")?.body)
    }

    /// Today's note itself, with nothing in Back: the most recent other note, never today's note again (asked before
    /// Core had it in Trash, Core answered with the very note being trashed).
    @Test func trashingTodaysNoteOpensTheMostRecentNote() async {
        let (model, source) = await model()
        model.trashNote()
        #expect(await until { model.currentID != nil && model.currentID != "today" })
        #expect(await until { source.asked.contains("trash today") })
        #expect(!source.asked.dropFirst().contains { $0.hasPrefix("today") })
    }

    /// Trash a note that isn't open: the page stays as it is.
    @Test func trashingAnotherNoteLeavesThePageAlone() async {
        let (model, source) = await model()
        let text = model.text
        model.trashNote("rb")
        #expect(await until { source.asked.contains("trash rb") })
        #expect(model.currentID == "today" && model.text == text)
    }

    /// Typing that reaches the model after the trash (the page's last debounce) is never saved for the trashed note.
    @Test func noSaveForANoteAfterItsTrash() async {
        let (model, source) = await model()
        model.open("rel")
        await until { model.currentID == "rel" }
        model.edit(model.text + "\nlast words")
        model.trashNote()
        model.edit(model.text + "\ntoo late")
        #expect(await until { source.asked.contains("trash rel") })
        try? await Task.sleep(for: .milliseconds(120))
        let trash = source.asked.firstIndex(of: "trash rel")!
        #expect(!source.asked[trash...].contains { $0.hasPrefix("save rel") })
        #expect(source.asked[..<trash].contains { $0.hasPrefix("save rel") })
    }

    /// The open note goes to Trash on another device: the page leaves it too, with a quiet word and no Undo.
    @Test func aNoteTrashedElsewhereLeavesThePage() async {
        let (model, source) = await model()
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.open("rel")
        await until { model.currentID == "rel" }
        try? await source.data.trash("rel")
        model.reconcile()
        #expect(await until { model.currentID == "today" })
        #expect(toast?.message.contains("another device") == true && toast?.action == nil)
    }

    @Test func backAndForwardWalkTheNotesOpened() async {
        let (model, _) = await model()
        model.open("rel")
        await until { model.currentID == "rel" }
        model.open("qw")
        await until { model.currentID == "qw" }
        model.goBack()
        #expect(await until { model.currentID == "rel" })
        #expect(model.canGoForward)
        model.goForward()
        #expect(await until { model.currentID == "qw" })
    }

    @Test func movingANoteToAFolderOffersUndo() async {
        let (model, source) = await model()
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.move("rb", to: "ideas")
        #expect(await until { toast != nil })
        #expect(source.asked.last == "move rb ideas" && toast?.message.contains("Ideas") == true)
        if case .undo(let undo)? = toast?.action { undo() }
        #expect(await until { source.asked.last == "move rb harbor" })
    }

    @Test func paletteSearchesAndCreatesInTheOpenNotesFolder() async {
        let (model, source) = await model()
        model.open("rel")
        await until { model.currentID == "rel" }
        model.openPalette()
        model.searchPalette("rollback")
        #expect(await until { !model.paletteHits.isEmpty })
        #expect(model.paletteHits.map(\.id) == ["rb", "rel", "dep", "su"])
        #expect(model.paletteHits.first?.marks == [0..<9])
        model.create(titled: "Load [[test]] | results")
        #expect(await until { model.note(model.currentID)?.title == "Load test results" })
        #expect(source.asked.contains("create Load test results") && model.paletteQuery == nil)
        #expect(model.note(model.currentID)?.folderID == "harbor")
    }

    @Test func foldersStartClosedTheOpenNotesFolderOpensAndDailyAndTemplatesFrameThem() async {
        let (model, _) = await model()
        #expect(model.folders.first?.isDaily == true && model.folders.last?.isTemplates == true)
        #expect(!model.openFolders.contains("harbor"))
        model.open("rel")
        #expect(await until { model.openFolders.contains("harbor") })
        #expect(model.templates.map(\.title) == ["Checklist", "Daily", "Meeting"])
    }

    @Test func historyShowsWhatAVersionChanged() async {
        let (model, _) = await model()
        model.open("rel")
        await until { model.currentID == "rel" }
        model.toggle(.history)
        await until { !model.versions.isEmpty }
        model.pickVersion(13)
        await until { model.historyBody != nil }
        let lines = model.historyLines
        #expect(lines.contains { $0.kind == .removed && $0.text == "- The queue worker moves to a new host" })
        #expect(lines.contains { $0.kind == .added && $0.text == "- Postgres 16, with the migration below" })
        #expect(model.escape() && model.historyPick == nil)
    }

    @Test func theLauncherOffersLoreFromAnywhere() {
        let shell = ShellModel(defaults: Scratch().defaults)
        let rows = Launcher.rank(Launcher.entries(shell, query: "lore"), query: "lore")
        #expect(rows.first?.entry.target == .route(.lore))
        #expect(rows.contains { $0.entry.target == .action(.lore(.search("lore"))) })
        #expect(Route.lore.key == "⇧⌘O")
    }
}
