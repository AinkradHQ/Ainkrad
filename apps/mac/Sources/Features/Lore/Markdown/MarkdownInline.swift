import Foundation

/// A piece of inline Markdown (bold, code, a `[[link]]`, a `{{placeholder}}`) inside one line: its whole range and the
/// text a reader sees. Offsets are absolute UTF-16.
struct InlineSpan: Equatable, Sendable {
    let range: NSRange
    let content: NSRange
}

enum MarkdownInline {
    // Built once; NSRegularExpression is thread-safe for matching.
    private static let code = regex("`[^`\\n]+`")
    private static let bold = regex("\\*\\*[^*\\n]+?\\*\\*")
    private static let link = regex("\\[\\[([^\\[\\]\\n|]+)(?:\\|([^\\[\\]\\n]+))?\\]\\]")
    private static let placeholder = regex("\\{\\{[^{}\\n]+\\}\\}")

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // A literal pattern: it compiles or the package doesn't ship.
        try! NSRegularExpression(pattern: pattern)  // swiftlint:disable:this force_try
    }

    /// The titles `[[linked]]` in `range` of `text`, code aside.
    static func linkTargets(in text: NSString, range: NSRange) -> [String] {
        let string = text as String
        let coded = code.matches(in: string, range: range).map(\.range)
        return link.matches(in: string, range: range)
            .filter { m in !coded.contains { NSIntersectionRange($0, m.range).length > 0 } }
            .map { text.substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespaces) }
    }

    /// The spans in `range` of `text`. Inline code wins: nothing inside it is Markdown.
    static func spans(in text: NSString, range: NSRange) -> [InlineSpan] {
        let string = text as String
        var spans: [InlineSpan] = []
        for m in code.matches(in: string, range: range) {
            let r = m.range
            spans.append(InlineSpan(range: r, content: NSRange(location: r.location + 1, length: r.length - 2)))
        }
        func free(_ r: NSRange) -> Bool { !spans.contains { NSIntersectionRange($0.range, r).length > 0 } }
        for m in link.matches(in: string, range: range) where free(m.range) {
            // `[[target|alias]]` reads as its alias.
            let alias = m.range(at: 2)
            spans.append(InlineSpan(range: m.range, content: alias.location == NSNotFound ? m.range(at: 1) : alias))
        }
        for m in bold.matches(in: string, range: range) where free(m.range) {
            let r = m.range
            spans.append(InlineSpan(range: r, content: NSRange(location: r.location + 2, length: r.length - 4)))
        }
        for m in placeholder.matches(in: string, range: range) where free(m.range) {
            spans.append(InlineSpan(range: m.range, content: m.range))
        }
        return spans.sorted { $0.range.location < $1.range.location }
    }
}
