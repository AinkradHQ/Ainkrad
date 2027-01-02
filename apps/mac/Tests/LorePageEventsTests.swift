import AinkradKit
import AinkradUI
import Foundation
import Testing

@testable import AinkradMac

/// What the editor page says, as `LorePage` hands it to the model: typing kept by the note it was typed in (the page
/// holds it 250 ms, so it can arrive after a switch or a History pick), a page of another bridge version taking nothing,
/// and Esc going to the page while it has the keyboard.
@MainActor
struct LorePageEventsTests {
    private func opened(_ source: FakeLoreSource) async -> LoreModel {
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
        model.saver.settle = .milliseconds(20)
        model.start()
        await until { model.currentID == "today" }
        model.open("rel")
        await until { model.currentID == "rel" }
        return model
    }

    /// Typed in one note, sent by the page after another note opened: saved in the note it was typed in.
    @Test func typingArrivingAfterASwitchIsSavedInItsNote() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        let typed = model.text + "\nTyped just before switching"
        model.open("qw")
        await until { model.currentID == "qw" }
        LorePage.handle(.changed(noteID: "rel", markdown: typed, baseVersion: nil), model: model)
        #expect(await until { source.saved.contains { $0.id == "rel" && $0.body == typed } })
        #expect(model.currentID == "qw" && !model.text.contains("Typed just before"))
    }

    /// Typed, then a version picked in History before the page sent it: still saved.
    @Test func typingArrivingAfterAHistoryPickIsSaved() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        let typed = model.text + "\nTyped, then History"
        model.toggle(.history)
        model.pickVersion(13)
        LorePage.handle(.changed(noteID: "rel", markdown: typed, baseVersion: nil), model: model)
        #expect(await until { source.saved.contains { $0.id == "rel" && $0.body == typed } })
    }

    /// A note in Trash takes no typing that arrives late.
    @Test func lateTypingForATrashedNoteIsDropped() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        model.trashNote("rel")
        #expect(await until { source.asked.contains("trash rel") })
        LorePage.handle(.changed(noteID: "rel", markdown: "late", baseVersion: nil), model: model)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!source.saved.contains { $0.body == "late" })
    }

    /// A page of another bridge version: the page says so, and nothing typed is taken.
    @Test func aPageOfAnotherVersionTakesNoEdits() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        LorePage.handle(.ready(protocolVersion: NoteEditorBridge.protocolVersion + 1), model: model)
        #expect(model.pageMismatch)
        LorePage.handle(.changed(noteID: "rel", markdown: model.text + "\nx", baseVersion: nil), model: model)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(source.saved.isEmpty)
        LorePage.handle(.ready(protocolVersion: NoteEditorBridge.protocolVersion), model: model)
        #expect(!model.pageMismatch)
    }

    /// While the page has the keyboard, Esc is the page's (its input method, `/` menu, `[[` picker); ⌘K's still closes.
    @Test func escGoesToThePageWhileItHasTheKeyboard() async {
        let model = await opened(FakeLoreSource())
        model.toggle(.outline)
        LorePage.handle(.focus(true), model: model)
        #expect(!model.escape())
        #expect(model.slide == .outline)
        LorePage.handle(.focus(false), model: model)
        #expect(model.escape())
        #expect(model.slide == nil)
        model.openPalette()
        #expect(model.escape() && model.paletteQuery == nil)
    }

    /// Another device's change reached this Mac while the page's typing on the older version was unsent: the save goes
    /// from the version the page typed on, so Core merges both (or asks), never writes over the other device's edit.
    @Test func typingOnAnOlderVersionIsSavedFromThatVersion() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        let old = model.coreVersion
        let oldText = model.text
        let index = source.all.firstIndex { $0.id == "rel" }!
        source.all[index].version = old + 1
        source.all[index].body = oldText + "\nFrom air-mac"
        model.heardChange()
        #expect(await until { model.coreVersion == old + 1 })
        #expect(model.textVersion == old + 1)
        LorePage.handle(.changed(noteID: "rel", markdown: oldText + "\nTyped here", baseVersion: old), model: model)
        #expect(await until { source.asked.contains("save rel \(old)") })
        #expect(!source.asked.contains("save rel \(old + 1)"))
    }

    /// The page typed on while this Mac's own save was on its way, and names the version before it: the words go on the
    /// version that save made, so Core never takes this Mac's next save for a second writer (2027-01-01 walk).
    @Test func typingOnThisMacsOwnEarlierVersionIsSavedFromItsNewest() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        let old = model.coreVersion
        LorePage.handle(.changed(noteID: "rel", markdown: model.text + "\none", baseVersion: old), model: model)
        #expect(await until { source.saved.count == 1 && model.saver.pending.isEmpty })
        LorePage.handle(.changed(noteID: "rel", markdown: model.text + "\ntwo", baseVersion: old), model: model)
        #expect(await until { source.saved.count == 2 })
        #expect(source.saved.map(\.base) == [old, old + 1])
        LorePage.handle(.changed(noteID: "rel", markdown: model.text + "\nthree", baseVersion: old), model: model)
        #expect(await until { source.saved.count == 3 })
        #expect(source.saved[2].base == old + 2)
    }

    /// The bridge carries the versions both ways: the document's, and the one the page's typing is based on.
    @Test func theBridgeCarriesTheVersions() throws {
        let event = NoteEditorEvent(body: [
            "type": "changed", "noteId": "rel", "markdown": "x", "version": 3, "baseVersion": 7,
        ])
        #expect(event == .changed(noteID: "rel", markdown: "x", baseVersion: 7))
        let json = NoteEditorCommand.setDocument(noteID: "rel", markdown: "x", version: 5).json
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["version"] as? Int == 5)
        #expect(NoteEditorBridge.protocolVersion == 4)
    }
}
