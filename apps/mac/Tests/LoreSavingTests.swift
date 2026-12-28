import AinkradKit
import AinkradUI
import Foundation
import Testing

@testable import AinkradMac

/// Lore never loses text (the senior review, 2026-12-19): failed saves are kept per note and retried, kept on disk
/// across a quit, overlaps resolve against the page's text now, one save flies per note, merges rebase newer typing,
/// a refusal stops, Trash waits for the last save, and an old open never takes the page. Saves are scripted to answer,
/// fail, wait and come back out of order.
@MainActor
struct LoreSavingTests {
    private func model(
        _ source: FakeLoreSource = FakeLoreSource(), pending: PendingStore = .memory, open id: String? = "rel"
    ) async -> LoreModel {
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: pending)
        model.saver.settle = .milliseconds(20)
        model.saver.retryEvery = .milliseconds(50)
        model.start()
        await until { model.currentID == "today" }
        if let id {
            model.open(id)
            await until { model.currentID == id }
        }
        return model
    }

    private func overlap(_ theirs: String, version: Int = 20, regions: [Overlap.Region] = []) -> SaveOutcome {
        .conflict(Overlap(theirs: theirs, version: version, device: "air-mac", at: .now, regions: regions))
    }

    // MARK: 1. Failed saves after switching notes

    @Test func aFailedSaveIsKeptForItsNoteAndRetriedAfterSwitching() async {
        let source = FakeLoreSource()
        source.saves = [.fail(.unreachable)]
        let model = await model(source)
        model.edit(model.text + "\nKept")
        model.flush()
        #expect(await until { model.save == .offline })
        model.open("qw")
        await until { model.currentID == "qw" }
        // Retried on its own, while another note is open; Core gets the text.
        #expect(await until { source.saved.contains { $0.id == "rel" && $0.body.hasSuffix("\nKept") } })
        #expect(await until { model.saver.pending["rel"] == nil })
    }

    @Test func pendingTextWinsWhenItsNoteOpensAgain() async {
        let source = FakeLoreSource()
        source.saves = [.fail(.invalid(message: "Not now.", fields: [:]))]
        let model = await model(source)
        model.edit(model.text + "\nMine")
        model.flush()
        #expect(await until { model.problem == "Not now." })
        model.open("qw")
        await until { model.currentID == "qw" }
        model.open("rel")
        #expect(await until { model.currentID == "rel" })
        #expect(model.text.hasSuffix("\nMine") && model.save == .failed)
    }

    @Test func anOverlapOnALeftNoteShowsWhenItOpens() async {
        let source = FakeLoreSource()
        let model = await model(source)
        let base = model.text
        source.saves = [.hold(then: .answer(overlap(base + "\ntheirs")))]
        model.edit(base + "\nmine")
        model.flush()
        await until { !source.held.isEmpty }
        model.open("qw")
        await until { model.currentID == "qw" }
        source.release()
        #expect(await until { model.saver.conflicts["rel"] != nil })
        #expect(model.sheet == nil)
        model.open("rel")
        #expect(await until { model.currentID == "rel" })
        #expect(model.sheet == .conflict)
    }

    // MARK: 2. Kept on disk

    @Test func textTypedOfflineSurvivesAQuitAndSavesAtTheNextLaunch() async throws {
        let scratch = Scratch()
        let store = PendingStore(folder: scratch.folder)
        let offline = FakeLoreSource()
        offline.saves = [.fail(.unreachable), .fail(.unreachable), .fail(.unreachable)]
        var first: LoreModel? = await model(offline, pending: store)
        first?.edit((first?.text ?? "") + "\nWritten on a plane")
        #expect(await until { store.load()["rel"]?.body.hasSuffix("on a plane") == true })
        first = nil  // the app quits (or is killed): nothing but the file is left

        let online = FakeLoreSource()
        let second = await model(online, pending: store, open: nil)
        second.open("rel")
        #expect(await until { second.currentID == "rel" })
        // The text is back on the page, and it saves.
        #expect(second.text.hasSuffix("Written on a plane"))
        #expect(await until { online.saved.contains { $0.body.hasSuffix("on a plane") } })
        #expect(await until { store.load().isEmpty })
    }

    // MARK: 3, 4. Overlaps

    @Test func theOverlapResolvesAgainstTheTextTypedAfterTheSend() async {
        let source = FakeLoreSource()
        let model = await model(source)
        let base = "# Release\na\nb\nc"
        model.saver.edit("rel", body: base, base: 14, baseBody: base)
        model.saver.flush("rel")
        await until { model.saver.pending["rel"] == nil }
        // Sent: line b changed. Then, before Core answers, more typing on another line.
        source.saves = [.hold(then: .answer(overlap("# Release\na\nB (air)\nc", version: 30)))]
        model.edit("# Release\na\nb (mac)\nc")
        model.flush()
        await until { !source.held.isEmpty }
        model.edit("# Release\na\nb (mac)\nc\nlater line")
        source.release()
        #expect(await until { model.sheet == .conflict })
        #expect(model.conflict?.lines(model.text).mine == "b (mac)")
        model.keep(mine: true)
        #expect(await until { source.saved.last?.base == 30 })
        #expect(source.saved.last?.body == "# Release\na\nb (mac)\nc\nlater line")
    }

    @Test func keepBothKeepsTheirLineThenMineAndEveryOtherEditOfMine() {
        let conflict = NoteConflict(
            noteID: "n", base: "a\nx\nc",
            overlap: Overlap(
                theirs: "a\ntheirs\nc", version: 7, device: "air-mac", at: .now,
                regions: [.init(line: 2, base: "x\n", head: "theirs\n", yours: "mine\n")]))
        let current = "top\na\nmine\nc\nextra"
        #expect(conflict.lines(current) == ("mine", "theirs"))
        #expect(conflict.resolved(current, keep: .both) == "top\na\ntheirs\nmine\nc\nextra")
        #expect(conflict.resolved(current, keep: .theirs) == "top\na\ntheirs\nc\nextra")
        #expect(conflict.resolved(current, keep: .ours) == current)
    }

    @Test func aTitleClashPicksTheTitleAndKeepsTheRest() {
        let conflict = NoteConflict(
            noteID: "n", base: "# Release\nbody",
            overlap: Overlap(
                theirs: "# Release\nbody\ntheir line", version: 7, device: "air-mac", at: .now,
                title: .init(base: "Release", head: "Release 2.4", yours: "Release plan")))
        let current = "# Release\nbody\nmy line"
        #expect(conflict.lines(current) == ("my line", "their line") || conflict.lines(current).mine == "Release plan")
        #expect(conflict.resolved(current, keep: .theirs).hasPrefix("# Release 2.4\n"))
        #expect(conflict.resolved(current, keep: .ours).hasPrefix("# Release plan\n"))
        let titleOnly = NoteConflict(
            noteID: "n", base: "# A\nx",
            overlap: Overlap(
                theirs: "# A\nx", version: 7, device: "air-mac", at: .now,
                title: .init(base: "A", head: "B", yours: "C")))
        #expect(titleOnly.lines("# A\nx") == ("C", "B"))
        #expect(titleOnly.resolved("# A\nx", keep: .ours) == "# C\nx")
    }

    /// Past Core's edit budget the overlap is one region at line 1 with empty texts: the choice is between Core's note
    /// and this Mac's, never the empty texts.
    @Test func aWholeNoteOverlapChoosesBetweenWholeNotes() {
        let theirs = "# Release\nall new"
        let conflict = NoteConflict(
            noteID: "n", base: "# Release\nold",
            overlap: Overlap(
                theirs: theirs, version: 7, device: "air-mac", at: .now,
                regions: [.init(line: 1, base: "", head: "", yours: "")]))
        let current = "# Mine\nmine"
        #expect(conflict.overlap.wholeNote)
        // A real one-line overlap at line 1 is not the whole note.
        let oneLine = Overlap(
            theirs: theirs, version: 7, device: "air-mac", at: .now,
            regions: [.init(line: 1, base: "# Release", head: "# Released", yours: "# Mine")])
        #expect(!oneLine.wholeNote)
        #expect(conflict.lines(current) == (current, theirs))
        #expect(conflict.resolved(current, keep: .ours) == current)
        #expect(conflict.resolved(current, keep: .theirs) == theirs)
        #expect(conflict.resolved(current, keep: .both) == theirs + "\n\n" + current)
    }

    // MARK: 5, 6. One save in flight, merges rebased

    @Test func oneSaveFliesPerNoteAndTheRestGoesOnTheNewVersion() async {
        let source = FakeLoreSource()
        let model = await model(source)
        source.saves = [.hold(then: nil)]
        model.edit(model.text + "\none")
        model.flush()
        await until { !source.held.isEmpty }
        model.edit(model.text + "\ntwo")
        model.flush()
        #expect(source.asked.filter { $0.hasPrefix("save rel") }.count == 1)
        source.release()
        #expect(await until { source.saved.count == 2 })
        #expect(source.saved[1].base == source.saved[0].base + 1)
        #expect(source.saved[1].body.hasSuffix("\none\ntwo"))
        #expect(await until { model.saver.pending.isEmpty })
    }

    @Test func aMergeRebasesTheTypingSinceSoTheNextSaveKeepsTheirLines() async {
        let source = FakeLoreSource()
        let model = await model(source)
        let base = model.text
        let sent = base + "\nmine"
        let merged = "Their first line\n" + sent
        source.saves = [
            .hold(
                then: .answer(
                    .merged(
                        NoteItem(id: "rel", folderID: "harbor", body: merged, version: 40),
                        SaveOutcome.Merge(device: "air-mac", at: .now, lines: 1, heading: nil, version: 39))))
        ]
        model.edit(sent)
        model.flush()
        await until { !source.held.isEmpty }
        model.edit(sent + "\nmore")
        source.release()
        #expect(await until { source.saved.last?.base == 40 })
        #expect(source.saved.last?.body == merged + "\nmore")
        #expect(model.text == merged + "\nmore" && model.merged?.device == "air-mac")
    }

    // MARK: 7. A plain 409

    @Test func aPlain409InTrashStopsWithCoresWords() async {
        let source = FakeLoreSource()
        let model = await model(source)
        source.saves = [.fail(.conflict(message: "Restore it first."))]
        try? await source.data.trash("rel")
        model.edit(model.text + "\nlate")
        model.flush()
        #expect(await until { model.problem == "Restore it first." })
        let asked = source.asked.count
        try? await Task.sleep(for: .milliseconds(150))
        #expect(source.asked.count == asked, "never retried on its own")
        #expect(model.saver.pending["rel"] != nil)
    }

    @Test func aPlain409OnALiveNoteAsksWhichToKeep() async {
        let source = FakeLoreSource()
        let model = await model(source)
        source.saves = [.fail(.conflict(message: "The note changed since."))]
        model.edit(model.text + "\nmine")
        model.flush()
        #expect(await until { model.sheet == .conflict })
        #expect(model.conflict?.overlap.theirs == source.data.all.first { $0.id == "rel" }?.body)
    }

    // MARK: 8, 9, 10

    @Test func trashWaitsForTheLastSave() async {
        let source = FakeLoreSource()
        let model = await model(source)
        model.edit(model.text + "\nlast words")
        model.trashNote()
        #expect(await until { source.asked.contains("trash rel") })
        let save = source.asked.firstIndex { $0.hasPrefix("save rel") }
        let trash = source.asked.firstIndex(of: "trash rel")
        #expect(save != nil && save! < trash!)
    }

    @Test func anOldOpenThatAnswersLateNeverTakesThePage() async {
        let source = FakeLoreSource()
        let model = await model(source, open: nil)
        source.holdNotes = ["rb", "qw"]
        model.open("rb")
        model.open("qw")
        await until { source.isHoldingNote("rb") && source.isHoldingNote("qw") }
        source.releaseNote("qw")
        #expect(await until { model.currentID == "qw" })
        source.releaseNote("rb")
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.currentID == "qw")
    }

    @Test func hiddenNotesClearOnceCoresListsAgree() async {
        let source = FakeLoreSource()
        let model = await model(source)
        model.trashNote("rb")
        #expect(await until { source.asked.contains("trash rb") })
        model.reconcile()
        #expect(model.hidden.isEmpty && model.trash.contains { $0.id == "rb" })
    }

    // MARK: A Core older than Lore

    /// Today's note answers 404 (a Core without Lore's routes): one clear state, nothing made or queued, until Retry
    /// finds Lore.
    @Test func aCoreWithoutLoreSaysSoAndMakesNothingUntilRetry() async {
        for missing in [CoreError.unexpected(status: 404), .notFound(message: "Not found.")] {
            let source = FakeLoreSource()
            source.failNext = missing
            let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
            model.start()
            #expect(await until { model.coreLacksLore })
            model.newNote()
            model.createLinked("Load test results")
            model.edit("typed anyway")
            try? await Task.sleep(for: .milliseconds(50))
            #expect(!source.asked.contains { $0.hasPrefix("create") || $0.hasPrefix("save") })
            #expect(source.asked.filter { $0.hasPrefix("today") }.count == 1, "no second try on its own")
            #expect(model.saver.pending.isEmpty && model.currentID == nil)
            model.retryLore()
            #expect(await until { !model.coreLacksLore && model.currentID == "today" })
        }
    }

    @Test func aSaveTo404IsNotRetried() async {
        let source = FakeLoreSource()
        let model = await model(source)
        source.saves = [.fail(.unexpected(status: 404))]
        model.edit(model.text + "\nx")
        model.flush()
        #expect(await until { model.problem != nil })
        let asked = source.asked.count
        try? await Task.sleep(for: .milliseconds(150))
        #expect(source.asked.count == asked)
    }

    // MARK: Core's answer, mapped

    @Test func coresSaveAnswersMapToLoresOutcomes() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        func note(_ body: String, merged: MergedFrom? = nil) -> Note {
            Note(
                value1: NoteSummary(
                    id: "not_1", folderId: "nfd_1", title: "Release", preview: "", pinned: false, version: 16,
                    wordCount: 2, linkedCount: 0, updatedBy: "air-mac", createdAt: at, updatedAt: at),
                value2: .init(body: body, linksOut: [], mergedFrom: merged))
        }
        #expect(
            CoreLoreSource.outcome(.saved(note("# Release")))
                == .saved(NoteItem(note("# Release").summary, body: "# Release")))
        let merge = MergedFrom(version: 15, device: "air-mac", at: at, lines: 2, section: "What is new")
        guard case .merged(_, let m) = CoreLoreSource.outcome(.saved(note("# R", merged: merge))) else {
            Issue.record("not a merge")
            return
        }
        #expect(m == SaveOutcome.Merge(device: "air-mac", at: at, lines: 2, heading: "What is new", version: 15))
        let region = OverlapRegion(line: 2, base: "x\n", head: "theirs\n", yours: "mine\n")
        let clash = TitleClash(base: "A", head: "B", yours: "C")
        guard
            case .conflict(let o) = CoreLoreSource.outcome(
                .overlap(head: note("a\ntheirs"), regions: [region], title: clash))
        else {
            Issue.record("not an overlap")
            return
        }
        #expect(o.theirs == "a\ntheirs" && o.version == 16 && o.device == "air-mac")
        #expect(o.regions == [Overlap.Region(line: 2, base: "x\n", head: "theirs\n", yours: "mine\n")])
        #expect(o.title == Overlap.Titles(base: "A", head: "B", yours: "C"))
    }

    private func opened(_ source: FakeLoreSource) async -> LoreModel { await model(source, open: nil) }

    /// L-25: "Couldn't save" says it retries only when it does.
    @Test func theFailedHoverMatchesWhetherLoreRetries() async {
        let source = FakeLoreSource()
        let model = await opened(source)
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

/// The line merge under the overlap sheet and the rebase.
struct LineMergeTests {
    @Test func cleanChangesOnBothSidesMerge() {
        let pieces = LineMerge.merge(base: "a\nb\nc\nd", ours: "a\nB\nc\nd", theirs: "a\nb\nc\nD\ne")
        #expect(LineMerge.text(pieces) == "a\nB\nc\nD\ne")
    }

    @Test func theSameLineChangedTwiceIsAConflictUnlessAlike() {
        let pieces = LineMerge.merge(base: "a\nb\nc", ours: "a\nmine\nc", theirs: "a\ntheirs\nc")
        #expect(pieces == [.clean(["a"]), .conflict(ours: ["mine"], theirs: ["theirs"]), .clean(["c"])])
        #expect(LineMerge.text(pieces) == nil)
        let alike = LineMerge.merge(base: "a\nb", ours: "a\nsame", theirs: "a\nsame")
        #expect(LineMerge.text(alike) == "a\nsame")
    }

    @Test func insertsAtTheEndAndNoTrailingNewlineDontGlue() {
        #expect(LineMerge.text(LineMerge.merge(base: "a\nb", ours: "A\nb", theirs: "a\nb\nc")) == "A\nb\nc")
        #expect(LineMerge.text(LineMerge.merge(base: "a\n", ours: "a\nx\n", theirs: "z\na\n")) == "z\na\nx\n")
    }
}
