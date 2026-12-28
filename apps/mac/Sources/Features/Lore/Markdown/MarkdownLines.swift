import Foundation

/// One line of a note, classified for what the app reads without an editor (title, outline, counts, card preview).
/// Offsets are UTF-16 (NSString); `range` leaves out the line break.
struct MarkdownLine: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case blank
        /// `#`–`###` and the space: `marker` is the length of `## `.
        case heading(level: Int, marker: Int)
        /// `- ` (or `* `), `indent` leading spaces; `marker` runs to the text.
        case bullet(indent: Int, marker: Int)
        /// `- [ ] ` / `- [x] `.
        case task(indent: Int, done: Bool, marker: Int)
        case quote(marker: Int)
        /// A fence line, opening or closing.
        case fence
        /// A line inside a fence.
        case code
        /// `| a | b |`; a `|---|` row is the separator (no words).
        case tableRow(separator: Bool)
        /// `---`.
        case rule
        /// `![alt](url)` alone on its line.
        case image(alt: String, url: String)
        case paragraph
    }

    let range: NSRange
    let kind: Kind

    /// The length of the line's leading Markdown (0 for none).
    var markerLength: Int {
        switch kind {
        case .heading(_, let m), .bullet(_, let m), .task(_, _, let m), .quote(let m): m
        default: 0
        }
    }
}

/// Splits a note into classified lines. Pure: tests and the styler share it.
enum MarkdownLines {
    static func parse(_ text: String) -> [MarkdownLine] {
        let ns = text as NSString
        var lines: [MarkdownLine] = []
        var location = 0
        var inFence = false
        let length = ns.length
        repeat {
            var end = 0
            var contentsEnd = 0
            ns.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let range = NSRange(location: location, length: contentsEnd - location)
            let line = ns.substring(with: range)
            let kind: MarkdownLine.Kind
            if line.hasPrefix("```") {
                kind = .fence
                inFence.toggle()
            } else if inFence {
                kind = .code
            } else {
                kind = classify(line)
            }
            lines.append(MarkdownLine(range: range, kind: kind))
            location = end
        } while location < length
        // A note that ends in a line break has one more, empty, line: the caret can sit on it.
        if length > 0, ns.character(at: length - 1) == 0x0A {
            let empty = NSRange(location: length, length: 0)
            lines.append(MarkdownLine(range: empty, kind: inFence ? .code : .blank))
        }
        return lines
    }

    private static func classify(_ line: String) -> MarkdownLine.Kind {
        if line.trimmingCharacters(in: .whitespaces).isEmpty { return .blank }
        let spaces = line.prefix { $0 == " " }.count
        let rest = line.dropFirst(spaces)
        if spaces == 0, let level = headingLevel(line) { return .heading(level: level, marker: level + 1) }
        if rest.hasPrefix("- [ ] ") || rest.hasPrefix("- [x] ") || rest.hasPrefix("- [X] ") {
            return .task(indent: spaces, done: rest.dropFirst(3).first != " ", marker: spaces + 6)
        }
        if rest.hasPrefix("- ") || rest.hasPrefix("* ") { return .bullet(indent: spaces, marker: spaces + 2) }
        if spaces == 0, line.hasPrefix("> ") { return .quote(marker: 2) }
        if spaces == 0, line == ">" { return .quote(marker: 1) }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed == "---" || trimmed == "***" { return .rule }
        if let image = image(trimmed) { return .image(alt: image.alt, url: image.url) }
        if trimmed.hasPrefix("|") {
            let cells = trimmed.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            let separator = !cells.isEmpty && cells.allSatisfy { !$0.isEmpty && $0.allSatisfy { "-:".contains($0) } }
            return .tableRow(separator: separator)
        }
        return .paragraph
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...3).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private static func image(_ line: String) -> (alt: String, url: String)? {
        guard line.hasPrefix("!["), line.hasSuffix(")"), let close = line.range(of: "](") else { return nil }
        let alt = String(line[line.index(line.startIndex, offsetBy: 2)..<close.lowerBound])
        let url = String(line[close.upperBound..<line.index(before: line.endIndex)])
        // Only a link a picture loads from is a picture; anything else (ftp, a typo) stays a line of text.
        let scheme = URL(string: url)?.scheme?.lowercased() ?? ""
        guard !url.contains(" "), ["https", "http", "file", "data"].contains(scheme) else { return nil }
        return (alt, url)
    }
}
