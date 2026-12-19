import Foundation

/// A heading in a note, for the Outline.
public struct LoreHeading: Hashable, Sendable {
    public let level: Int
    public let title: String
    /// Where the heading's line starts (UTF-16), for `LoreEditorController.jump(toHeading:)`.
    public let offset: Int

    public init(level: Int, title: String, offset: Int) {
        self.level = level
        self.title = title
        self.offset = offset
    }
}

/// What the app reads from a note's Markdown without an editor: its title, outline, counts, links and card preview.
public enum LoreMarkdown {
    /// The first `# ` line's text.
    public static func title(_ text: String) -> String? {
        for line in MarkdownLines.parse(text) {
            if case .heading(1, let marker) = line.kind {
                return substring(
                    text, NSRange(location: line.range.location + marker, length: line.range.length - marker))
            }
        }
        return nil
    }

    /// Where the title's words are (the first `# ` line after its marker), for Rename to select.
    public static func titleRange(_ text: String) -> NSRange? {
        for line in MarkdownLines.parse(text) {
            if case .heading(1, let marker) = line.kind {
                return NSRange(location: line.range.location + marker, length: line.range.length - marker)
            }
        }
        return nil
    }

    /// The title a note saves with: its first `# ` line, else its first line of text; Markdown markers stripped, never
    /// from inside a code block. Nil for a note with no text.
    public static func saveTitle(_ text: String) -> String? {
        for line in MarkdownLines.parse(text) {
            if case .heading(1, let marker) = line.kind {
                let words = plain(
                    substring(text, NSRange(location: line.range.location + marker, length: line.range.length - marker))
                )
                if !words.trimmingCharacters(in: .whitespaces).isEmpty {
                    return words.trimmingCharacters(in: .whitespaces)
                }
            }
        }
        for line in MarkdownLines.parse(text) {
            switch line.kind {
            case .blank, .fence, .code, .rule, .image, .tableRow: continue
            default:
                let words = plain(
                    substring(
                        text,
                        NSRange(
                            location: line.range.location + line.markerLength,
                            length: line.range.length - line.markerLength))
                ).trimmingCharacters(in: .whitespaces)
                if !words.isEmpty { return words }
            }
        }
        return nil
    }

    /// Every heading 1–3 outside code, in order.
    public static func headings(_ text: String) -> [LoreHeading] {
        MarkdownLines.parse(text).compactMap { line in
            guard case .heading(let level, let marker) = line.kind else { return nil }
            let title = substring(
                text, NSRange(location: line.range.location + marker, length: line.range.length - marker))
            return LoreHeading(level: level, title: plain(title), offset: line.range.location)
        }
    }

    /// Words a reader sees: Markdown markers don't count.
    public static func wordCount(_ text: String) -> Int {
        var count = 0
        for line in MarkdownLines.parse(text) {
            switch line.kind {
            case .fence, .rule, .blank: continue
            case .image(let alt, _): count += words(alt)
            case .tableRow(_, true, _): continue
            default:
                let body = substring(
                    text,
                    NSRange(
                        location: line.range.location + line.markerLength, length: line.range.length - line.markerLength
                    ))
                count += words(plain(body).replacingOccurrences(of: "|", with: " "))
            }
        }
        return count
    }

    /// Checklist items done, of all.
    public static func checklist(_ text: String) -> (done: Int, total: Int) {
        var done = 0
        var total = 0
        for line in MarkdownLines.parse(text) {
            if case .task(_, let isDone, _) = line.kind {
                total += 1
                if isDone { done += 1 }
            }
        }
        return (done, total)
    }

    /// Every wikilink target, alias left out, each once, in order.
    public static func wikilinks(_ text: String) -> [String] {
        let ns = text as NSString
        var seen: Set<String> = []
        var out: [String] = []
        for line in MarkdownLines.parse(text) where line.hasInline {
            for span in MarkdownInline.spans(in: ns, range: line.range) {
                if case .wikilink(let target) = span.kind, seen.insert(target).inserted { out.append(target) }
            }
        }
        return out
    }

    /// Up to `lines` lines of plain text after the title, markers stripped: a card's preview.
    public static func preview(_ text: String, lines limit: Int) -> [String] {
        var out: [String] = []
        for line in MarkdownLines.parse(text) where out.count < limit {
            switch line.kind {
            case .heading(1, _), .blank, .fence, .code, .rule, .image, .tableRow: continue
            default:
                let body = substring(
                    text,
                    NSRange(
                        location: line.range.location + line.markerLength, length: line.range.length - line.markerLength
                    ))
                let words = plain(body).trimmingCharacters(in: .whitespaces)
                if !words.isEmpty { out.append(words) }
            }
        }
        return out
    }

    /// The first `limit` checklist items: done or not, and their plain text.
    public static func tasks(_ text: String, limit: Int) -> [(done: Bool, text: String)] {
        var out: [(Bool, String)] = []
        for line in MarkdownLines.parse(text) where out.count < limit {
            if case .task(_, let done, let marker) = line.kind {
                let body = substring(
                    text, NSRange(location: line.range.location + marker, length: line.range.length - marker))
                out.append((done, plain(body)))
            }
        }
        return out
    }

    // MARK: Helpers

    /// Inline Markdown as the words it shows: `**a**` → a, `[[t|b]]` → b, `` `c` `` → c.
    static func plain(_ text: String) -> String {
        let ns = text as NSString
        var out = ""
        var cursor = 0
        for span in MarkdownInline.spans(in: ns, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: span.range.location - cursor))
            out += ns.substring(with: span.content)
            cursor = NSMaxRange(span.range)
        }
        out += ns.substring(from: cursor)
        return out
    }

    private static func words(_ text: String) -> Int {
        text.split { $0.isWhitespace }.filter { $0.contains { $0.isLetter || $0.isNumber } }.count
    }

    private static func substring(_ text: String, _ range: NSRange) -> String {
        (text as NSString).substring(with: range)
    }
}
