import Foundation
import Testing

@testable import AinkradEditor

/// Each tool and key as an edit: the text after it, and where the selection lands.
struct EditTests {
    /// `text` with `|` as the caret, or `⟦…⟧` as a selection.
    private func parse(_ marked: String) -> (String, NSRange) {
        var text = marked
        if let caret = text.range(of: "|") {
            let at = text.utf16.distance(from: text.startIndex, to: caret.lowerBound)
            text.removeSubrange(caret)
            return (text, NSRange(location: at, length: 0))
        }
        let open = text.range(of: "⟦")!
        let start = text.utf16.distance(from: text.startIndex, to: open.lowerBound)
        text.removeSubrange(open)
        let close = text.range(of: "⟧")!
        let end = text.utf16.distance(from: text.startIndex, to: close.lowerBound)
        text.removeSubrange(close)
        return (text, NSRange(location: start, length: end - start))
    }

    private func mark(_ text: String, _ selection: NSRange) -> String {
        let ns = text as NSString
        if selection.length == 0 { return ns.replacingCharacters(in: selection, with: "|") }
        return ns.replacingCharacters(in: selection, with: "⟦" + ns.substring(with: selection) + "⟧")
    }

    private func tool(_ tool: LoreTool, _ marked: String) -> String {
        let (text, selection) = parse(marked)
        guard let edit = LoreEdits.apply(tool, text: text, selection: selection) else { return "nil" }
        return mark(edit.applied(to: text), edit.selection)
    }

    @Test func headingTogglesAndChangesLevel() {
        #expect(tool(.heading(2), "Rollout |plan") == "## Rollout |plan")
        #expect(tool(.heading(2), "## Rollout |plan") == "Rollout |plan")
        #expect(tool(.heading(1), "## Rollout| plan") == "# Rollout| plan")
    }

    @Test func boldWrapsAndUnwraps() {
        #expect(tool(.bold, "is ⟦€38 a month⟧;") == "is **⟦€38 a month⟧**;")
        #expect(tool(.bold, "is **⟦€38 a month⟧**;") == "is ⟦€38 a month⟧;")
        #expect(tool(.bold, "is **€38| a month**;") == "is €38| a month;")
        #expect(tool(.bold, "a | b") == "a **|** b")
    }

    @Test func listAndChecklistPrefixEveryLineAndToggle() {
        #expect(tool(.list, "Start it| beside") == "- Start it| beside")
        #expect(tool(.list, "- Start it| beside") == "Start it| beside")
        #expect(tool(.checklist, "- Start| it") == "- [ ] Start| it")
        #expect(tool(.checklist, "⟦a\nb⟧") == "⟦- [ ] a\n- [ ] b⟧")
        #expect(tool(.checklist, "⟦- [ ] a\n- [x] b⟧") == "⟦a\nb⟧")
    }

    @Test func codeBlockInsertsAFence() {
        #expect(tool(.codeBlock, "|") == "```sh\n|\n```")
        #expect(tool(.codeBlock, "⟦ls -la⟧") == "```sh\n⟦ls -la⟧\n```")
    }

    @Test func linkTypesTheBracketsOrLinksTheSelection() {
        #expect(tool(.link, "follows |") == "follows [[|")
        #expect(tool(.link, "follows ⟦Harbor deploy⟧.") == "follows [[Harbor deploy]]|.")
    }

    @Test func returnContinuesAListAndAnEmptyItemEndsIt() {
        func newline(_ marked: String) -> String {
            let (text, selection) = parse(marked)
            guard let edit = LoreEdits.newline(text: text, selection: selection) else { return "nil" }
            return mark(edit.applied(to: text), edit.selection)
        }
        #expect(newline("- one|") == "- one\n- |")
        #expect(newline("  - [x] done|") == "  - [x] done\n  - [ ] |")
        #expect(newline("- one\n- |") == "- one\n|")
        #expect(newline("plain|") == "nil")
    }

    @Test func tabIndentsListItems() {
        let (text, selection) = parse("- a|")
        let edit = LoreEdits.indent(text: text, selection: selection, outdent: false)
        #expect(edit.map { mark($0.applied(to: text), $0.selection) } == "  - a|")
        let (t2, s2) = parse("  - a|")
        let out = LoreEdits.indent(text: t2, selection: s2, outdent: true)
        #expect(out.map { mark($0.applied(to: t2), $0.selection) } == "- a|")
        #expect(LoreEdits.indent(text: "plain", selection: NSRange(location: 2, length: 0), outdent: false) == nil)
    }

    @Test func aCheckboxClickTogglesItsLine() {
        let text = "- [ ] a\n- [x] b"
        let on = LoreEdits.toggleTask(text: text, at: 2, selection: NSRange(location: 0, length: 0))
        #expect(on?.applied(to: text) == "- [x] a\n- [x] b")
        let off = LoreEdits.toggleTask(text: text, at: 10, selection: NSRange(location: 0, length: 0))
        #expect(off?.applied(to: text) == "- [ ] a\n- [ ] b")
        #expect(LoreEdits.toggleTask(text: "plain", at: 1, selection: NSRange(location: 0, length: 0)) == nil)
    }

    @Test func thePickerFindsItsQueryAndCompletesTheLink() {
        let text = "Rollout follows [[har"
        let trigger = LoreEdits.linkTrigger(text: text, caret: (text as NSString).length)
        #expect(trigger?.query == "har")
        #expect(trigger?.start == 16)
        #expect(LoreEdits.linkTrigger(text: "done [[A]] x", caret: 12) == nil)
        let edit = LoreEdits.completeLink(text: text, caret: (text as NSString).length, title: "Harbor deploy")
        #expect(edit.map { mark($0.applied(to: text), $0.selection) } == "Rollout follows [[Harbor deploy]]|")
        // A `]]` already after the caret is taken in, not doubled.
        let closed = "x [[ha]] y"
        let e2 = LoreEdits.completeLink(text: closed, caret: 6, title: "Harbor")
        #expect(e2?.applied(to: closed) == "x [[Harbor]] y")
    }

    @Test func activeToolsFollowTheCaret() {
        let text = "## Head\n- [ ] task **bold** [[Link]]\n```\ncode\n```"
        func at(_ word: String, plus: Int = 1) -> Set<LoreTool> {
            let r = (text as NSString).range(of: word)
            return LoreEdits.activeTools(text: text, selection: NSRange(location: r.location + plus, length: 0))
        }
        #expect(at("Head") == [.heading(2)])
        #expect(at("bold") == [.checklist, .bold])
        #expect(at("Link") == [.checklist, .link])
        #expect(at("code") == [.codeBlock])
    }

    @Test @MainActor func thePickerRanksAndMarksLetters() {
        let rows = LoreEditorController.rank(
            [
                .init(id: "1", title: "2026-12-17 Harbor standup", folder: "Meetings"),
                .init(id: "2", title: "Harbor deploy", folder: "Harbor"),
                .init(id: "3", title: "On-call handbook", folder: "Harbor"),
                .init(id: "4", title: "Lentil soup", folder: "Recipes"),
            ], query: "har")
        #expect(rows.map(\.candidate.id) == ["2", "1", "3"])
        #expect(rows[0].matched == [0, 1, 2])
        #expect(rows[2].text == "On-call handbook · Harbor")
    }
}
