import Foundation

/// A dock tool, or its key in the editor.
public enum LoreTool: Hashable, Sendable {
    case heading(Int)
    case bold
    case list
    case checklist
    case codeBlock
    case link
}

/// One replacement in a note and where the selection lands after it: every tool, key and click edit is one of these,
/// applied through the text view so Undo has it.
struct LoreEdit: Equatable, Sendable {
    let range: NSRange
    let replacement: String
    let selection: NSRange

    /// The text after the edit (tests, and the controller with no text view).
    func applied(to text: String) -> String {
        (text as NSString).replacingCharacters(in: range, with: replacement)
    }
}

/// The edits themselves, pure: text and selection in, one replacement out.
enum LoreEdits {
    // MARK: Tools

    static func apply(_ tool: LoreTool, text: String, selection: NSRange) -> LoreEdit? {
        switch tool {
        case .heading(let level): heading(level, text: text, selection: selection)
        case .bold: bold(text: text, selection: selection)
        case .list: prefix("- ", text: text, selection: selection) { if case .bullet = $0 { true } else { false } }
        case .checklist:
            prefix("- [ ] ", text: text, selection: selection) { if case .task = $0 { true } else { false } }
        case .codeBlock: codeBlock(text: text, selection: selection)
        case .link: link(text: text, selection: selection)
        }
    }

    /// `## ` on the line; the same level again takes it off.
    private static func heading(_ level: Int, text: String, selection: NSRange) -> LoreEdit? {
        guard let line = line(at: selection.location, in: text) else { return nil }
        let marker = String(repeating: "#", count: max(1, min(3, level))) + " "
        let same: Bool = if case .heading(level, _) = line.kind { true } else { false }
        let new = same ? "" : marker
        let old = NSRange(location: line.range.location, length: line.markerLength)
        let delta = new.utf16.count - old.length
        return LoreEdit(range: old, replacement: new, selection: shifted(selection, from: old.location, by: delta))
    }

    /// `**` around the selection, or out of the bold it is in; with nothing selected, an empty pair to type into.
    private static func bold(text: String, selection: NSRange) -> LoreEdit? {
        let ns = text as NSString
        if let span = span(.bold, around: selection, in: text) {
            let inner = ns.substring(with: span.content)
            let offset = max(0, selection.location - span.content.location)
            return LoreEdit(
                range: span.range, replacement: inner,
                selection: NSRange(
                    location: span.range.location + offset, length: min(selection.length, inner.utf16.count)))
        }
        let inner = ns.substring(with: selection)
        return LoreEdit(
            range: selection, replacement: "**\(inner)**",
            selection: NSRange(location: selection.location + 2, length: selection.length))
    }

    /// A list or checklist marker on every selected line; all of them already that kind takes it off.
    private static func prefix(
        _ marker: String, text: String, selection: NSRange, isKind: (MarkdownLine.Kind) -> Bool
    ) -> LoreEdit? {
        let lines = self.lines(in: selection, text: text)
        guard let first = lines.first, let last = lines.last else { return nil }
        let ns = text as NSString
        let all = lines.allSatisfy { isKind($0.kind) }
        var out: [String] = []
        for line in lines {
            let body = ns.substring(
                with: NSRange(
                    location: line.range.location + line.markerLength, length: line.range.length - line.markerLength))
            out.append(all ? body : marker + body)
        }
        let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        let replacement = out.joined(separator: "\n")
        if lines.count == 1 {
            let delta = replacement.utf16.count - range.length
            return LoreEdit(
                range: range, replacement: replacement, selection: shifted(selection, from: range.location, by: delta))
        }
        return LoreEdit(
            range: range, replacement: replacement,
            selection: NSRange(location: range.location, length: replacement.utf16.count))
    }

    /// A ```sh fence around the selected lines, or an empty one with the caret inside.
    private static func codeBlock(text: String, selection: NSRange) -> LoreEdit? {
        let lines = self.lines(in: selection, text: text)
        guard let first = lines.first, let last = lines.last else { return nil }
        let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        let body = (text as NSString).substring(with: range)
        let opening = "```sh\n"
        if body.isEmpty {
            return LoreEdit(
                range: range, replacement: opening + "\n```",
                selection: NSRange(location: range.location + opening.utf16.count, length: 0))
        }
        return LoreEdit(
            range: range, replacement: opening + body + "\n```",
            selection: NSRange(location: range.location + opening.utf16.count, length: body.utf16.count))
    }

    /// `[[` at the caret (the picker opens), or the selection made a link.
    private static func link(text: String, selection: NSRange) -> LoreEdit? {
        if selection.length > 0 {
            let inner = (text as NSString).substring(with: selection)
            return LoreEdit(
                range: selection, replacement: "[[\(inner)]]",
                selection: NSRange(location: selection.location + inner.utf16.count + 4, length: 0))
        }
        return LoreEdit(
            range: selection, replacement: "[[", selection: NSRange(location: selection.location + 2, length: 0))
    }

    // MARK: Keys

    /// Return in a list item: the next item, or, on an empty one, the end of the list. Nil: an ordinary line break.
    static func newline(text: String, selection: NSRange) -> LoreEdit? {
        guard selection.length == 0, let line = line(at: selection.location, in: text) else { return nil }
        let ns = text as NSString
        let indent: Int
        let marker: String
        switch line.kind {
        case .bullet(let i, _):
            indent = i
            marker = ns.substring(with: NSRange(location: line.range.location + i, length: 2))
        case .task(let i, _, _):
            indent = i
            marker = "- [ ] "
        default: return nil
        }
        guard selection.location >= line.range.location + line.markerLength else { return nil }
        let body = ns.substring(
            with: NSRange(
                location: line.range.location + line.markerLength, length: line.range.length - line.markerLength))
        if body.trimmingCharacters(in: .whitespaces).isEmpty {
            return LoreEdit(
                range: line.range, replacement: "", selection: NSRange(location: line.range.location, length: 0))
        }
        let insert = "\n" + String(repeating: " ", count: indent) + marker
        return LoreEdit(
            range: selection, replacement: insert,
            selection: NSRange(location: selection.location + insert.utf16.count, length: 0))
    }

    /// Tab / ⇧Tab on list lines: two spaces in or out. Nil when a line isn't a list item.
    static func indent(text: String, selection: NSRange, outdent: Bool) -> LoreEdit? {
        let lines = self.lines(in: selection, text: text)
        guard let first = lines.first, let last = lines.last, lines.allSatisfy(\.isList) else { return nil }
        let ns = text as NSString
        let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        var out: [String] = []
        var firstDelta = 0
        for (i, line) in lines.enumerated() {
            var body = ns.substring(with: line.range)
            if outdent {
                let drop = min(2, body.prefix { $0 == " " }.count)
                body.removeFirst(drop)
                if i == 0 { firstDelta = -drop }
            } else {
                body = "  " + body
                if i == 0 { firstDelta = 2 }
            }
            out.append(body)
        }
        let replacement = out.joined(separator: "\n")
        if lines.count == 1 {
            return LoreEdit(
                range: range, replacement: replacement,
                selection: NSRange(
                    location: max(range.location, selection.location + firstDelta), length: selection.length))
        }
        return LoreEdit(
            range: range, replacement: replacement,
            selection: NSRange(location: range.location, length: replacement.utf16.count))
    }

    /// A click on a checkbox: `[ ]` ↔ `[x]` on the line at `offset`.
    static func toggleTask(text: String, at offset: Int, selection: NSRange) -> LoreEdit? {
        guard let line = line(at: offset, in: text), case .task(let indent, let done, _) = line.kind else { return nil }
        return LoreEdit(
            range: NSRange(location: line.range.location + indent + 3, length: 1), replacement: done ? " " : "x",
            selection: selection)
    }

    // MARK: Links

    /// `[[` and what follows it up to the caret, on the caret's line, with no `]` between: the picker's query and where
    /// the `[[` starts.
    static func linkTrigger(text: String, caret: Int, lines: [MarkdownLine]? = nil) -> (start: Int, query: String)? {
        let all = lines ?? MarkdownLines.parse(text)
        guard let line = all.first(where: { contains($0, caret) }), line.hasInline else { return nil }
        let ns = text as NSString
        let before = ns.substring(with: NSRange(location: line.range.location, length: caret - line.range.location))
        guard let open = before.range(of: "[[", options: .backwards) else { return nil }
        let query = String(before[open.upperBound...])
        guard !query.contains("]"), !query.contains("["), query.utf16.count <= 80 else { return nil }
        let start = line.range.location + before.utf16.distance(from: before.startIndex, to: open.lowerBound)
        return (start, query)
    }

    /// `[[query` (and a `]]` right after the caret) becomes `[[title]]`, the caret after it.
    static func completeLink(text: String, caret: Int, title: String) -> LoreEdit? {
        guard let trigger = linkTrigger(text: text, caret: caret) else { return nil }
        let ns = text as NSString
        var end = caret
        if end + 2 <= ns.length, ns.substring(with: NSRange(location: end, length: 2)) == "]]" { end += 2 }
        let link = "[[\(title)]]"
        return LoreEdit(
            range: NSRange(location: trigger.start, length: end - trigger.start), replacement: link,
            selection: NSRange(location: trigger.start + link.utf16.count, length: 0))
    }

    // MARK: State

    /// What the caret is in, for the dock's lit tools.
    /// `lines`: the text's lines when the caller has them (the text view parses once per change).
    static func activeTools(text: String, selection: NSRange, lines: [MarkdownLine]? = nil) -> Set<LoreTool> {
        var tools: Set<LoreTool> = []
        let all = lines ?? MarkdownLines.parse(text)
        guard let line = all.first(where: { contains($0, selection.location) }) else { return tools }
        switch line.kind {
        case .heading(let level, _): tools.insert(.heading(level))
        case .bullet: tools.insert(.list)
        case .task: tools.insert(.checklist)
        case .fence, .code: tools.insert(.codeBlock)
        default: break
        }
        if span(.bold, around: selection, in: text) != nil { tools.insert(.bold) }
        if line.hasInline {
            let spans = MarkdownInline.spans(in: text as NSString, range: line.range)
            if spans.contains(where: { if case .wikilink = $0.kind { inside($0.range, selection) } else { false } }) {
                tools.insert(.link)
            }
        }
        return tools
    }

    // MARK: Helpers

    static func line(at offset: Int, in text: String) -> MarkdownLine? {
        MarkdownLines.parse(text).first { contains($0, offset) }
    }

    static func lines(in selection: NSRange, text: String) -> [MarkdownLine] {
        let end = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        return MarkdownLines.parse(text).filter {
            $0.range.location <= end && NSMaxRange($0.range) >= selection.location
        }
    }

    /// A line holds an offset from its start through its end (the caret after its last character).
    static func contains(_ line: MarkdownLine, _ offset: Int) -> Bool {
        offset >= line.range.location && offset <= NSMaxRange(line.range)
    }

    private static func inside(_ range: NSRange, _ selection: NSRange) -> Bool {
        selection.location >= range.location && NSMaxRange(selection) <= NSMaxRange(range)
    }

    private static func span(_ kind: InlineSpan.Kind, around selection: NSRange, in text: String) -> InlineSpan? {
        guard let line = line(at: selection.location, in: text), line.hasInline else { return nil }
        return MarkdownInline.spans(in: text as NSString, range: line.range).first {
            $0.kind == kind && inside($0.range, selection)
        }
    }

    private static func shifted(_ selection: NSRange, from location: Int, by delta: Int) -> NSRange {
        guard selection.location >= location else { return selection }
        return NSRange(location: max(location, selection.location + delta), length: selection.length)
    }
}
