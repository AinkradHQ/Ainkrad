import Foundation

/// A piece of inline Markdown inside one line: its whole range, the markers hidden off the caret line, and the text
/// that stays. Offsets are absolute UTF-16.
struct InlineSpan: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case bold
        case code
        /// `[[target]]` or `[[target|alias]]`.
        case wikilink(target: String)
        /// `{{placeholder}}` in a template: drawn dim, selected whole on a click.
        case placeholder
    }

    let kind: Kind
    let range: NSRange
    let markers: [NSRange]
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

    /// The spans in `range` of `text`. Inline code wins: nothing inside it is Markdown.
    static func spans(in text: NSString, range: NSRange) -> [InlineSpan] {
        let string = text as String
        var spans: [InlineSpan] = []
        for m in code.matches(in: string, range: range) {
            let r = m.range
            spans.append(
                InlineSpan(
                    kind: .code, range: r,
                    markers: [
                        NSRange(location: r.location, length: 1), NSRange(location: NSMaxRange(r) - 1, length: 1),
                    ],
                    content: NSRange(location: r.location + 1, length: r.length - 2)))
        }
        func free(_ r: NSRange) -> Bool { !spans.contains { NSIntersectionRange($0.range, r).length > 0 } }
        for m in link.matches(in: string, range: range) where free(m.range) {
            let r = m.range
            let target = text.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let alias = m.range(at: 2)
            let content = alias.location == NSNotFound ? m.range(at: 1) : alias
            spans.append(
                InlineSpan(
                    kind: .wikilink(target: target), range: r,
                    markers: [
                        NSRange(location: r.location, length: content.location - r.location),
                        NSRange(location: NSMaxRange(content), length: NSMaxRange(r) - NSMaxRange(content)),
                    ],
                    content: content))
        }
        for m in bold.matches(in: string, range: range) where free(m.range) {
            let r = m.range
            spans.append(
                InlineSpan(
                    kind: .bold, range: r,
                    markers: [
                        NSRange(location: r.location, length: 2), NSRange(location: NSMaxRange(r) - 2, length: 2),
                    ],
                    content: NSRange(location: r.location + 2, length: r.length - 4)))
        }
        for m in placeholder.matches(in: string, range: range) where free(m.range) {
            spans.append(InlineSpan(kind: .placeholder, range: m.range, markers: [], content: m.range))
        }
        return spans.sorted { $0.range.location < $1.range.location }
    }
}
