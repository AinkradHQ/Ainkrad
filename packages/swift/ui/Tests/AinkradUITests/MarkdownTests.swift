import Foundation
import Testing

@testable import AinkradUI

/// Agent answers parse into the blocks the conversation draws.
struct MarkdownTests {
    @Test func fileLinksReadAsCodeAndWebLinksStayLinks() {
        let line = MarkdownBlock.inlineText(
            "See [README.md](file:///w/README.md), [ci](.github/ci.yml) and [site](https://example.com)")
        let runs = line.runs.filter { $0.link != nil || $0.inlinePresentationIntent == InlinePresentationIntent.code }
        #expect(runs.map { String(line[$0.range].characters) } == ["README.md", "ci", "site"])
        #expect(runs.map { $0.link?.absoluteString } == [nil, nil, "https://example.com"])
        // A bold link stays bold.
        let bold = MarkdownBlock.inlineText("**[b.rs](file:///w/b.rs)**").runs.first?.inlinePresentationIntent
        #expect(bold == [.code, .stronglyEmphasized])
    }

    @Test func listsParagraphsAndCodeSplitIntoBlocks() {
        let text = """
            In this repo:

            - **Build and fix**: run `make build`.
            - **Reviews**: code review.
              1. nested step

            ```swift
            let a = 1
            ```
            What first?
            """
        #expect(
            MarkdownBlock.parse(text) == [
                .paragraph("In this repo:"),
                .list([
                    .init(marker: "•", text: "**Build and fix**: run `make build`.", depth: 0),
                    .init(marker: "•", text: "**Reviews**: code review.", depth: 0),
                    .init(marker: "1.", text: "nested step", depth: 1),
                ]),
                .code(language: "swift", "let a = 1"),
                .paragraph("What first?"),
            ])
    }

    @Test func tablesHeadingsAndQuotes() {
        let text = "## Result\n| File | Lines |\n|---|---:|\n| a.ts | +8 |\n> Note"
        #expect(
            MarkdownBlock.parse(text) == [
                .heading(level: 2, "Result"),
                .table(header: ["File", "Lines"], rows: [["a.ts", "+8"]]),
                .quote("Note"),
            ])
    }

    @Test func aTableAsksForRoomToReadItsColumns() {
        let long = String(repeating: "word ", count: 40)
        let short = MarkdownBlock.tableWidth(header: ["a", "b"], rows: [["1", "2"]])
        let noted = MarkdownBlock.tableWidth(header: ["a", "Note"], rows: [["1", long], ["2"]])
        // A short table fits anywhere; a long note keeps a readable column, and no more than that.
        #expect(short < 100)
        #expect(noted > 240 && noted < 320)
        #expect(MarkdownBlock.tableWidth(header: [], rows: []) < 100)
    }
}

/// Diffs show what changed, with a little context, from text pairs or a git patch.
struct DiffTests {
    @Test func textPairsKeepContextAroundChanges() {
        let old = (1...10).map(String.init).joined(separator: "\n")
        let new = old.replacingOccurrences(of: "5", with: "five")
        let lines = DiffLine.lines(old: old, new: new, context: 1)
        #expect(lines.map(\.text) == ["4", "5", "five", "6"])
        #expect(DiffLine.counts(lines) == (1, 1))
    }

    @Test func aFinalNewlineIsNotALine() {
        #expect(DiffLine.counts(DiffLine.lines(old: nil, new: "one\ntwo\n")) == (2, 0))
        #expect(DiffLine.counts(DiffLine.lines(old: "", new: "one\n")) == (1, 0))
        #expect(DiffLine.counts(DiffLine.lines(old: "a\nb\n", new: "a\nc\n")) == (1, 1))
    }

    @Test func patchesDropFileHeaders() {
        let lines = DiffLine.lines(patch: "--- a/x\n+++ b/x\n@@ -1 +1,2 @@\n # demo\n+hello")
        #expect(lines == [.init(.hunk, "@@ -1 +1,2 @@"), .init(.kept, "# demo"), .init(.added, "hello")])
    }
}
