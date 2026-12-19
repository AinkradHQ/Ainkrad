import AppKit
import Foundation
import Testing

@testable import AinkradEditor

/// The Lore audit's editor rows: titles without markers or code, Rename's selection, only loadable images, Tab on a
/// mixed selection, a read-only pointer, the picker after Esc, and the dock's tools on a new note.
@MainActor
struct AuditFixTests {
    @Test func aSaveTitleHasNoMarkersAndNeverComesFromCode() {
        #expect(LoreMarkdown.saveTitle("# **Release** 2.4\nx") == "Release 2.4")
        #expect(LoreMarkdown.saveTitle("## Goals\n- a") == "Goals")
        #expect(LoreMarkdown.saveTitle("- [ ] Buy [[Lentil soup]]") == "Buy Lentil soup")
        #expect(LoreMarkdown.saveTitle("```sh\n# not a title\n```\nReal words") == "Real words")
        #expect(LoreMarkdown.saveTitle("\n\n") == nil)
    }

    @Test func renameSelectsTheTitlesWords() {
        let text = "intro\n# Release 2.4\nbody"
        let range = LoreMarkdown.titleRange(text)
        #expect(range.map { (text as NSString).substring(with: $0) } == "Release 2.4")
    }

    @Test func onlyALoadableURLIsAPicture() {
        let kinds = MarkdownLines.parse("![a](https://x/y.png)\n![b](ftp://x/y.png)\n![c](data:image/png;base64,AA)")
            .map(\.kind)
        #expect(kinds[0] == .image(alt: "a", url: "https://x/y.png"))
        #expect(kinds[1] == .paragraph)
        #expect(kinds[2] == .image(alt: "c", url: "data:image/png;base64,AA"))
    }

    private func editor(_ text: String) -> (EditorTextView, LoreEditorController) {
        let controller = LoreEditorController()
        let tv = EditorTextView()
        tv.controller = controller
        tv.string = text
        controller.attach(tv)
        return (tv, controller)
    }

    @Test func tabOnAMixedSelectionKeepsTheText() {
        let (tv, _) = editor("- a\nplain")
        tv.setSelectedRange(NSRange(location: 0, length: 9))
        tv.insertTab(nil)
        #expect(tv.string == "- a\nplain")
    }

    @Test func theDockFollowsANewNotesCaret() async {
        let (tv, controller) = editor("- [ ] task")
        tv.setSelectedRange(NSRange(location: 8, length: 0))
        controller.selectionChanged(in: tv)
        #expect(controller.activeTools.contains(.checklist))
        let (other, _) = editor("plain")
        other.setSelectedRange(NSRange(location: 2, length: 0))
        controller.attach(other)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(controller.activeTools.isEmpty)
    }

    @Test func aPickerClosedByEscOpensForTheNextBrackets() {
        let (tv, controller) = editor("go [[har")
        controller.links = LoreEditorLinks(
            candidates: { _ in [LoreLinkCandidate(id: "1", title: "Harbor deploy", folder: nil)] },
            exists: { _ in true },
            open: { _ in }, create: { _ in })
        tv.setSelectedRange(NSRange(location: 8, length: 0))
        controller.selectionChanged(in: tv)
        #expect(controller.picker != nil)
        #expect(controller.dismissPopovers() && controller.picker == nil)
        // The brackets go and come back at the same place: the picker opens again.
        tv.string = "go "
        tv.setSelectedRange(NSRange(location: 3, length: 0))
        controller.selectionChanged(in: tv)
        tv.string = "go [[har"
        tv.setSelectedRange(NSRange(location: 8, length: 0))
        controller.selectionChanged(in: tv)
        #expect(controller.picker != nil)
    }

    /// Each note's text view keeps its own Undo: ⌘Z in one never changes another, and a text set from outside can't be
    /// undone into.
    @Test func eachNoteHasItsOwnUndo() {
        let (a, _) = editor("alpha")
        let (b, _) = editor("beta")
        a.setSelectedRange(NSRange(location: 5, length: 0))
        a.insertText("!", replacementRange: a.selectedRange())
        #expect(a.string == "alpha!")
        #expect(a.undoManager !== b.undoManager)
        b.undoManager?.undo()
        #expect(a.string == "alpha!" && b.string == "beta")
        a.forgetUndo()
        a.undoManager?.undo()
        #expect(a.string == "alpha!")
    }

    /// A dock tool's change is its own Undo step: one ⌘Z takes back the tool, not the typing before it.
    @Test func aToolIsOneUndoStep() {
        let (tv, controller) = editor("")
        let undo = tv.undoManager!
        // One group per key event in the app; by hand here.
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        tv.insertText("Plan", replacementRange: NSRange(location: 0, length: 0))
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        controller.apply(.heading(2))
        undo.endUndoGrouping()
        #expect(tv.string == "## Plan")
        tv.undoManager?.undo()
        #expect(tv.string == "Plan")
    }
}
