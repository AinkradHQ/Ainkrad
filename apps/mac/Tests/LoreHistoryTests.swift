import Foundation
import Testing

@testable import AinkradMac

/// History's rows, the Linked panel's other direction, what search says before Core answers, and the drawer in a narrow
/// window (2027-01-01 walk).
@MainActor
struct LoreHistoryTests {
    private func version(_ n: Int, seconds: Double, device: String = "studio-mac", kind: NoteVersion.Kind = .edited)
        -> NoteVersion
    {
        NoteVersion(
            n: n, kind: kind, at: Date(timeIntervalSince1970: seconds), device: device, wordsAdded: n,
            wordsRemoved: 1)
    }

    @Test func savesWithoutAPauseAreOneRowWithTheirWords() {
        let rows = NoteVersion.grouped([
            version(6, seconds: 1000), version(5, seconds: 900), version(4, seconds: 800),
            version(3, seconds: 500), version(2, seconds: 490, device: "air-mac"),
            version(1, seconds: 480, device: "air-mac", kind: .created),
        ])
        #expect(rows.map(\.n) == [6, 3, 2, 1])
        #expect(rows[0].wordsAdded == 15 && rows[0].wordsRemoved == 3)
    }

    @Test func linkedTitlesAreReadOutsideCode() {
        let text = "See [[Deploy|the steps]] and `[[not this]]`.\n```\n[[nor this]]\n```\n- [[ Rollback ]]\n"
        #expect(LoreMarkdown.linkTitles(text) == ["Deploy", "Rollback"])
    }

    @Test func searchSaysItIsSearchingUntilCoreAnswers() async {
        let model = LoreModel(source: FakeLoreSource(), defaults: Scratch().defaults, pending: .memory)
        model.searchPalette("nothing like this")
        model.searchShelf("nothing like this")
        #expect(model.paletteSearching && model.shelfSearching)
        #expect(await until { !model.paletteSearching && !model.shelfSearching })
        #expect(model.paletteHits.isEmpty && model.shelfHits.isEmpty)
    }

    @Test func aPinnedDrawerStillOpensInANarrowWindow() {
        let model = LoreModel(source: FakeLoreSource(), defaults: Scratch().defaults, pending: .memory)
        model.togglePin()
        model.toggleDrawer()
        #expect(!model.drawerShown)
        model.narrow = true
        model.toggleDrawer()
        #expect(model.drawerShown)
        #expect(model.escape() && !model.drawerShown)
        // Opened, then widened: it is docked, and doesn't float open when the window narrows again.
        model.toggleDrawer()
        model.narrow = false
        model.narrow = true
        #expect(!model.drawerShown)
    }

    @Test func theFirstNoteLoadsBehindAllNotes() async {
        let model = LoreModel(source: FakeLoreSource(), defaults: Scratch().defaults, pending: .memory)
        model.showAll(.all)
        model.start()
        #expect(await until { model.currentID != nil })
        #expect(model.place == .all)
    }

    @Test func aNoteAskedForBeforeLoreWasShownIsTheOneThatOpens() async {
        let source = FakeLoreSource()
        source.holdNotes = ["qw"]
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
        model.open("qw")
        model.start()
        #expect(await until { source.isHoldingNote("qw") })
        source.releaseNote("qw")
        #expect(await until { model.currentID == "qw" })
        #expect(!source.calls.asked.contains { $0.hasPrefix("today") })
    }

    @Test func aPickedRowThatANewerSaveFoldsInIsPutAway() {
        let model = LoreModel(source: FakeLoreSource(), defaults: Scratch().defaults, pending: .memory)
        model.showVersions([version(2, seconds: 100)])
        model.historyPick = 2
        model.showVersions([version(3, seconds: 160), version(2, seconds: 100)])
        #expect(model.versions.map(\.n) == [3] && model.historyPick == nil)
    }
}
