import AinkradKit
import AinkradUI
import Foundation
import Testing

@testable import AinkradMac

/// Lore's model against the made-up notes: it opens today's note (and gets back to it when Core does), saves a moment
/// after typing with the version it edited from, says so when Core merged or both changed a line, keeps the text when
/// offline, and its actions (Trash with Undo, Move, Back, ⌘K, folders, templates, Rename, ⌘⌫) reach the source.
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

    @Test func theLinksOutAreEachNoteOnceAndNeverItself() async {
        let (model, _) = await model()
        guard let other = model.note("rb")?.title, let own = model.note(model.currentID)?.title else {
            Issue.record("no notes")
            return
        }
        model.edit("See [[\(other)]], [[\(other.uppercased())]], [[\(own)]] and [[Not a note yet]].")
        #expect(model.linksTo.map(\.id) == ["rb"])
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

    /// A model on the made-up notes, its first note open.
    private func opened(
        _ source: FakeLoreSource = FakeLoreSource(), defaults: UserDefaults = Scratch().defaults,
        pending: PendingStore = .memory
    ) async -> LoreModel {
        let model = LoreModel(source: source, defaults: defaults, pending: pending)
        model.start()
        await until { model.currentID != nil }
        return model
    }

    /// L-2.
    @Test func notesInNoFolderHaveAHomeAndTheCountsAddUp() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        model.newNote(in: LoreModel.topLevel, title: "Loose idea")
        await until { !model.unfiled.isEmpty }
        #expect(model.unfiled.map(\.title) == ["Loose idea"])
        #expect(source.all.first { $0.title == "Loose idea" }?.folderID == nil)
        let folders = model.folders.filter { !$0.isTemplates }.map { model.notes(in: $0.id).count }.reduce(0, +)
        #expect(model.writing.count == folders + model.unfiled.count)
    }

    /// L-3: the page's width comes from the window's, less a pinned drawer.
    @Test func thePageWidthFollowsTheWindow() {
        #expect(LoreLayout.pageWidth(556, pinned: false, width: .narrow) == 556)
        #expect(LoreLayout.pageWidth(1400, pinned: true, width: .wide) == 1400 - LoreLayout.drawer - Space.s3)
        #expect(LoreLayout.pageWidth(900, pinned: true, width: .medium) == 900 - LoreLayout.drawerMedium - Space.s3)
    }

    /// Move to Notes: a note leaves its folder (dragged onto Notes, or Move to Folder → Notes), with Undo.
    @Test func aNoteMovesOutOfEveryFolderAndBack() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.move("rb", to: nil)
        await until { toast != nil }
        #expect(source.asked.last == "move rb -" && model.unfiled.map(\.id) == ["rb"])
        #expect(toast?.message == "Moved “Rollback runbook” to Notes")
        if case .undo(let undo)? = toast?.action { undo() }
        #expect(await until { source.asked.last == "move rb harbor" })
        #expect(model.unfiled.isEmpty)
    }

    /// L-6.
    @Test func aTemplateNoteIsNamedForTheDayAndTheTemplate() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        let day = LoreWords.todayTitle()
        #expect(model.templateTitle("tmeet") == "\(day) Meeting")
        model.newNote(template: "tmeet")
        await until { model.text.hasPrefix("# \(day) Meeting") }
        #expect(source.asked.last == "create \(day) Meeting")
        #expect(model.text.hasPrefix("# \(day) Meeting"))
    }

    /// L-12.
    @Test func dailyTakesDayNotesOnly() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        model.newNote(in: "daily", title: "Plain")
        #expect(await until { source.all.contains { $0.title == "Plain" } })
        #expect(source.all.first { $0.title == "Plain" }?.folderID != "daily")
    }

    /// L-13, L-15, L-16.
    @Test func theOverlapsTimeThePickersRowsAndCreateStayingOnThePage() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        let before = model.lastEditAt
        await until { Date.now > before.addingTimeInterval(0.01) }
        model.edit(model.text + "x")
        #expect(model.lastEditAt > before)
        let candidates = model.linkNotes
        // Every note, the open one too: a link to itself reads as solid (audit 2, L-17).
        #expect(candidates.count == model.writing.count)
        #expect(candidates.contains { $0.title == model.note(model.currentID)?.title })
        #expect(candidates.contains { $0.title == "Lentil soup" && $0.folder == "Recipes" })
        let page = model.currentID
        model.createLinked("Load test results")
        #expect(await until { source.all.contains { $0.title == "Load test results" } })
        #expect(model.currentID == page && source.all.contains { $0.title == "Load test results" })
    }

    /// L-21.
    @Test func theFirstRunHintShowsOnce() async {
        let defaults = Scratch().defaults
        let first = FakeLoreSource()
        first.all.removeAll { $0.day != nil }
        #expect(await opened(first, defaults: defaults).firstRun)
        let again = FakeLoreSource()
        again.all.removeAll { $0.day != nil }
        #expect(await !opened(again, defaults: defaults).firstRun)
    }

    /// L-26, L-27.
    @Test func templatesSortByNameAndLinksReadAsThePage() async {
        let model = await opened()
        #expect(model.notes(in: "tpl").map(\.title) == ["Checklist", "Daily", "Meeting"])
        let (line, marks) = LoreMarks.unbracketed("See [[Release 2.4]] now", [4..<19])
        #expect(line == "See Release 2.4 now" && marks == [4..<15])
    }

    /// L-32.
    @Test func aFolderRenameCanBeUndone() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.renamingFolder = "ideas"
        model.commitFolderName("Someday")
        #expect(await until { toast != nil })
        #expect(model.folder("ideas")?.name == "Someday")
        if case .undo(let undo)? = toast?.action { undo() }
        #expect(await until { model.folder("ideas")?.name == "Ideas" })
    }

    /// L-33.
    @Test func theTodayTemplateIsKeptByIdAndAnOldTitleStillWorks() async {
        let defaults = Scratch().defaults
        let model = await opened(defaults: defaults)
        defaults.set("tcheck", forKey: Prefs.loreTodayTemplate.key)
        #expect(model.todayTemplate?.title == "Checklist")
        defaults.set("Meeting", forKey: Prefs.loreTodayTemplate.key)
        #expect(model.todayTemplate?.id == "tmeet")
        // Daily is Core's own (its stored role): `/today` is asked without a template.
        defaults.set("Daily", forKey: Prefs.loreTodayTemplate.key)
        #expect(model.todayTemplate == nil)
        defaults.set("", forKey: Prefs.loreTodayTemplate.key)
        #expect(model.todayTemplate == nil)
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
        let model = await opened()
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
        let model = await opened(source)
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
        let model = await opened()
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

    /// A bad date is Core refusing a field (422): Lore says Core's words, never "offline" or "no Lore".
    @Test func aRefusedTodayIsNeitherOfflineNorNoLore() async {
        let source = FakeLoreSource()
        source.todayFails = .invalid(message: "Check the date.", fields: ["date": ["Give the date as YYYY-MM-DD."]])
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
        model.start()
        #expect(await until { model.todayFailure != nil })
        #expect(model.todayFailure != .unreachable && !model.coreLacksLore)
        #expect(model.currentID == nil)
    }
}
