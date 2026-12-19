import Foundation

/// One line of a note, classified for the live preview. Offsets are UTF-16 (NSString), the text view's units; `range`
/// leaves out the line break, `full` keeps it.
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
        /// A fence line; `opening` is false for the closing one.
        case fence(lang: String, opening: Bool)
        /// A line inside a fence.
        case code
        /// `| a | b |`: each cell's text range, absolute; the first row of a table is its header; a `|---|` row is
        /// the separator (drawn as nothing).
        case tableRow(header: Bool, separator: Bool, cells: [NSRange])
        /// `---`, drawn as three small squares.
        case rule
        /// `![alt](url)` alone on its line.
        case image(alt: String, url: String)
        case paragraph
    }

    let range: NSRange
    let full: NSRange
    let kind: Kind

    /// The length of the line's leading Markdown (0 for none).
    var markerLength: Int {
        switch kind {
        case .heading(_, let m), .bullet(_, let m), .task(_, _, let m), .quote(let m): m
        default: 0
        }
    }

    /// Whether inline Markdown (bold, code, links) is styled in it.
    var hasInline: Bool {
        switch kind {
        case .fence, .code, .rule, .image, .blank: false
        case .tableRow(_, let separator, _): !separator
        default: true
        }
    }

    var isList: Bool {
        switch kind {
        case .bullet, .task: true
        default: false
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
        var previousWasTable = false
        let length = ns.length
        repeat {
            var end = 0
            var contentsEnd = 0
            ns.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let range = NSRange(location: location, length: contentsEnd - location)
            let full = NSRange(location: location, length: end - location)
            let line = ns.substring(with: range)
            let kind: MarkdownLine.Kind
            if line.hasPrefix("```") {
                kind = .fence(lang: String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces), opening: !inFence)
                inFence.toggle()
            } else if inFence {
                kind = .code
            } else {
                kind = classify(line, at: location, afterTable: previousWasTable)
            }
            if case .tableRow = kind { previousWasTable = true } else { previousWasTable = false }
            lines.append(MarkdownLine(range: range, full: full, kind: kind))
            location = end
        } while location < length
        // A note that ends in a line break has one more, empty, line: the caret can sit on it.
        if length > 0, ns.character(at: length - 1) == 0x0A {
            let empty = NSRange(location: length, length: 0)
            lines.append(MarkdownLine(range: empty, full: empty, kind: inFence ? .code : .blank))
        }
        return lines
    }

    private static func classify(_ line: String, at start: Int, afterTable: Bool) -> MarkdownLine.Kind {
        let ns = line as NSString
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
            let cells = tableCells(ns, at: start)
            let separator =
                !cells.isEmpty
                && cells.allSatisfy { cell in
                    let text = ns.substring(with: NSRange(location: cell.location - start, length: cell.length))
                    return !text.isEmpty && text.allSatisfy { "-:".contains($0) }
                }
            return .tableRow(header: !afterTable, separator: separator, cells: cells)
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

    /// The cells between the pipes, trimmed, as absolute ranges.
    private static func tableCells(_ line: NSString, at start: Int) -> [NSRange] {
        var pipes: [Int] = []
        for i in 0..<line.length where line.character(at: i) == 0x7C { pipes.append(i) }
        // A row without its closing pipe still has a last cell.
        let trailing = line.substring(from: (pipes.last ?? 0) + 1).trimmingCharacters(in: .whitespaces)
        if !trailing.isEmpty { pipes.append(line.length) }
        var cells: [NSRange] = []
        for (a, b) in zip(pipes, pipes.dropFirst()) {
            var lo = a + 1
            var hi = b
            while lo < hi, line.character(at: lo) == 0x20 { lo += 1 }
            while hi > lo, line.character(at: hi - 1) == 0x20 { hi -= 1 }
            cells.append(NSRange(location: start + lo, length: hi - lo))
        }
        return cells
    }
}
