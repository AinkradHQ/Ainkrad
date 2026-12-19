import Foundation
import Testing

@testable import AinkradEditor

/// Lines, inline spans and what the app reads from a note.
struct ParsingTests {
    private func kinds(_ text: String) -> [MarkdownLine.Kind] { MarkdownLines.parse(text).map(\.kind) }

    @Test func linesAreClassified() {
        let k = kinds("# T\n## A\n- b\n  - c\n- [ ] d\n- [x] e\n> q\n---\n![cap](https://x/y.png)\nplain\n")
        #expect(k[0] == .heading(level: 1, marker: 2))
        #expect(k[1] == .heading(level: 2, marker: 3))
        #expect(k[2] == .bullet(indent: 0, marker: 2))
        #expect(k[3] == .bullet(indent: 2, marker: 4))
        #expect(k[4] == .task(indent: 0, done: false, marker: 6))
        #expect(k[5] == .task(indent: 0, done: true, marker: 6))
        #expect(k[6] == .quote(marker: 2))
        #expect(k[7] == .rule)
        #expect(k[8] == .image(alt: "cap", url: "https://x/y.png"))
        #expect(k[9] == .paragraph)
        // The empty line after the last break, where a caret can sit.
        #expect(k[10] == .blank)
    }

    @Test func fourHashesAndNoSpaceAreNotHeadings() {
        #expect(kinds("#### four") == [.paragraph])
        #expect(kinds("#tag") == [.paragraph])
    }

    @Test func fencesHoldCodeThatIsNotMarkdown() {
        let k = kinds("```sh\n# not a heading\n- not a list\n```\n# real")
        #expect(
            k == [
                .fence(lang: "sh", opening: true), .code, .code, .fence(lang: "", opening: false),
                .heading(level: 1, marker: 2),
            ])
        #expect(LoreMarkdown.headings("```\n# no\n```\n## yes").map(\.title) == ["yes"])
    }

    @Test func tablesHaveAHeaderCellsAndASeparator() {
        let text = "| Step | Who |\n|---|:-:|\n| Deploy | Jonas |"
        let lines = MarkdownLines.parse(text)
        let ns = text as NSString
        guard case .tableRow(true, false, let head) = lines[0].kind,
            case .tableRow(false, true, _) = lines[1].kind,
            case .tableRow(false, false, let row) = lines[2].kind
        else {
            Issue.record("not a table: \(lines.map(\.kind))")
            return
        }
        #expect(head.map { ns.substring(with: $0) } == ["Step", "Who"])
        #expect(row.map { ns.substring(with: $0) } == ["Deploy", "Jonas"])
    }

    @Test func inlineSpansFindBoldCodeLinksAndPlaceholders() {
        let text = "a **b** `c **d**` [[T]] [[T2|alias]] {{date}}" as NSString
        let spans = MarkdownInline.spans(in: text, range: NSRange(location: 0, length: text.length))
        #expect(spans.map(\.kind) == [.bold, .code, .wikilink(target: "T"), .wikilink(target: "T2"), .placeholder])
        #expect(text.substring(with: spans[0].content) == "b")
        #expect(text.substring(with: spans[1].content) == "c **d**")
        #expect(text.substring(with: spans[3].content) == "alias")
        #expect(spans[3].markers.map { text.substring(with: $0) } == ["[[T2|", "]]"])
    }

    @Test func aNoteReadsItsTitleOutlineAndCounts() {
        let note =
            "# Release\nShip **it** [[Harbor deploy]].\n## Before\n- [x] one\n- [ ] two [[Harbor deploy]]\n## After"
        #expect(LoreMarkdown.title(note) == "Release")
        #expect(LoreMarkdown.headings(note).map(\.title) == ["Release", "Before", "After"])
        #expect(LoreMarkdown.headings(note)[1].level == 2)
        #expect(LoreMarkdown.headings(note)[1].offset == (note as NSString).range(of: "## Before").location)
        #expect(LoreMarkdown.checklist(note) == (1, 2))
        #expect(LoreMarkdown.wikilinks(note) == ["Harbor deploy"])
        #expect(LoreMarkdown.wordCount(note) == 11)
        #expect(LoreMarkdown.preview(note, lines: 2) == ["Ship it Harbor deploy.", "Before"])
        let tasks = LoreMarkdown.tasks(note, limit: 3)
        #expect(tasks.map(\.done) == [true, false])
        #expect(tasks.map(\.text) == ["one", "two Harbor deploy"])
    }

    @Test func aliasesAreLeftOutOfLinks() {
        #expect(LoreMarkdown.wikilinks("[[A|x]] [[B]] [[A]]") == ["A", "B"])
    }

    @Test func dataURLsDecode() {
        #expect(ImageCache.decodeDataURL("data:text/plain;base64,aGk=") == Data("hi".utf8))
        #expect(ImageCache.decodeDataURL("data:image/svg+xml;utf8,%3Csvg%3E") == Data("<svg>".utf8))
    }
}
