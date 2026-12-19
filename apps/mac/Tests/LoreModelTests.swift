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
    private func settle(_ ms: Int = 60) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private func model() async -> (LoreModel, PreviewLoreSource) {
        let source = PreviewLoreSource()
        let model = LoreModel(source: source, defaults: Scratch().defaults)
        model.start()
        await settle()
        return (model, source)
    }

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
        try? await Task.sleep(for: Prefs.loreSaveSettle + .milliseconds(200))
        #expect(source.asked.filter { $0.hasPrefix("save") } == ["save today 3"])
        #expect(model.save == .saved)
        // The next save goes against the version Core answered with.
        model.edit(model.text + " three")
        model.flush()
        await settle()
        #expect(source.asked.last == "save today 4")
    }

    @Test func aMergeIsSaidAndTheMergedTextLands() async {
        let (model, source) = await model()
        let theirs = model.text + "\nFrom the air"
        source.nextSave = .merged(
            NoteItem(id: "today", folderID: "daily", body: theirs, version: 9, day: "today"),
            SaveOutcome.Merge(device: "air-mac", at: .now, lines: 1, heading: "Notes", version: 8))
        model.edit(model.text + "\nMine")
        model.flush()
        await settle()
        #expect(model.merged?.device == "air-mac" && model.text == theirs && model.save == .saved)
        #expect(LoreWords.merged(model.merged!).hasPrefix("1 line in “Notes”"))
    }

    @Test func anOverlapAsksAndKeepSelectedSavesOnTopOfCores() async {
        let (model, source) = await model()
        source.nextSave = .conflict(
            NoteConflict(noteID: "today", mine: "a\nmine", theirs: "a\ntheirs", device: "air-mac", at: .now, version: 7)
        )
        model.edit("a\nmine")
        model.flush()
        await settle()
        #expect(model.sheet == .conflict && model.conflict?.lines.theirs == "theirs")
        #expect(model.conflict?.both == "a\ntheirs\nmine")
        model.keep(mine: false)
        await settle()
        #expect(source.asked.last == "save today 7" && model.text == "a\ntheirs" && model.sheet == nil)
    }

    @Test func offlineKeepsTheTextAndRetrySendsIt() async {
        let (model, source) = await model()
        source.failNext = .unreachable
        model.edit(model.text + "\nOffline")
        model.flush()
        await settle()
        #expect(model.save == .offline && model.text.hasSuffix("Offline"))
        source.failNext = .invalid(message: "Too long", fields: [:])
        model.retry()
        await settle()
        #expect(model.save == .failed)
        model.retry()
        await settle()
        #expect(model.save == .saved)
    }

    @Test func trashLeavesAtOnceAndUndoBringsItBack() async {
        let (model, source) = await model()
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.open("rel")
        await settle()
        model.trashNote()
        #expect(model.note("rel") == nil)
        await settle()
        #expect(source.asked.contains("trash rel") && model.currentID == "today")
        guard case .undo(let undo)? = toast?.action else {
            Issue.record("no Undo")
            return
        }
        undo()
        await settle()
        #expect(model.note("rel") != nil && model.currentID == "rel")
    }

    @Test func backAndForwardWalkTheNotesOpened() async {
        let (model, _) = await model()
        model.open("rel")
        await settle()
        model.open("qw")
        await settle()
        model.goBack()
        await settle()
        #expect(model.currentID == "rel" && model.canGoForward)
        model.goForward()
        await settle()
        #expect(model.currentID == "qw")
    }

    @Test func movingANoteToAFolderOffersUndo() async {
        let (model, source) = await model()
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.move("rb", to: "ideas")
        await settle()
        #expect(source.asked.last == "move rb ideas" && toast?.message.contains("Ideas") == true)
        if case .undo(let undo)? = toast?.action { undo() }
        await settle()
        #expect(source.asked.last == "move rb harbor")
    }

    @Test func paletteSearchesAndCreatesInTheOpenNotesFolder() async {
        let (model, source) = await model()
        model.open("rel")
        await settle()
        model.openPalette()
        model.searchPalette("rollback")
        await settle(300)
        #expect(model.paletteHits.map(\.id) == ["rb", "rel", "dep", "su"])
        #expect(model.paletteHits.first?.marks == [0..<9])
        model.create(titled: "Load [[test]] | results")
        await settle()
        #expect(source.asked.last == "create Load test results" && model.paletteQuery == nil)
        #expect(model.note(model.currentID)?.folderID == "harbor")
    }

    @Test func foldersStartClosedTheOpenNotesFolderOpensAndDailyAndTemplatesFrameThem() async {
        let (model, _) = await model()
        #expect(model.folders.first?.isDaily == true && model.folders.last?.isTemplates == true)
        #expect(!model.openFolders.contains("harbor"))
        model.open("rel")
        await settle()
        #expect(model.openFolders.contains("harbor"))
        #expect(model.templates.map(\.title) == ["Checklist", "Daily", "Meeting"])
    }

    @Test func historyShowsWhatAVersionChanged() async {
        let (model, _) = await model()
        model.open("rel")
        await settle()
        model.toggle(.history)
        await settle()
        model.pickVersion(13)
        await settle()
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
