import SwiftUI

#if os(macOS)
import AppKit
#endif

/// Markdown as an agent writes it, drawn natively: paragraphs, headings, bulleted and numbered lists, quotes, code
/// blocks, tables and rules, with bold, italics, `code` and links inside them. Text is selectable.
public struct CoreMarkdown: View {
    let blocks: [MarkdownBlock]

    public init(_ text: String) { self.blocks = MarkdownBlock.parse(text) }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One block of a Markdown text. Parsed line by line; anything it doesn't recognise stays a paragraph, so nothing is
/// ever lost.
public enum MarkdownBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(level: Int, String)
    /// Items in order; `marker` is "•" or the item's number ("1.").
    case list([ListItem])
    case quote(String)
    case code(language: String?, String)
    case table(header: [String], rows: [[String]])
    case rule

    public struct ListItem: Equatable, Sendable {
        public let marker: String
        public let text: String
        /// Nesting depth, from the item's indent.
        public let depth: Int
    }

    public static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")[...]

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }

        while let line = lines.popFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                flush()
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                while let next = lines.popFirst(), !next.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(next)
                }
                blocks.append(.code(language: language.isEmpty ? nil : language, code.joined(separator: "\n")))
            } else if trimmed.isEmpty {
                flush()
            } else if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
            } else if ["---", "***", "___"].contains(trimmed) {
                flush()
                blocks.append(.rule)
            } else if trimmed.hasPrefix(">") {
                flush()
                var quote = [String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)]
                while let next = lines.first?.trimmingCharacters(in: .whitespaces), next.hasPrefix(">") {
                    quote.append(String(next.dropFirst()).trimmingCharacters(in: .whitespaces))
                    lines.removeFirst()
                }
                blocks.append(.quote(quote.joined(separator: "\n")))
            } else if trimmed.hasPrefix("|"), let next = lines.first, isTableRule(next) {
                flush()
                lines.removeFirst()
                var rows: [[String]] = []
                while let row = lines.first?.trimmingCharacters(in: .whitespaces), row.hasPrefix("|") {
                    rows.append(cells(row))
                    lines.removeFirst()
                }
                blocks.append(.table(header: cells(trimmed), rows: rows))
            } else if let item = listItem(line) {
                flush()
                var items = [item]
                while let next = lines.first, let more = listItem(next) {
                    items.append(more)
                    lines.removeFirst()
                }
                blocks.append(.list(items))
            } else {
                paragraph.append(trimmed)
            }
        }
        flush()
        return blocks
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return .heading(level: hashes, String(line.dropFirst(hashes + 1)))
    }

    private static func listItem(_ line: String) -> ListItem? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.count
        let rest = line.dropFirst(indent)
        let depth = indent / 2
        for bullet in ["- ", "* ", "+ "] where rest.hasPrefix(bullet) {
            return ListItem(marker: "•", text: String(rest.dropFirst(2)), depth: depth)
        }
        let digits = rest.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count < 4 else { return nil }
        let after = rest.dropFirst(digits.count)
        guard after.hasPrefix(". ") || after.hasPrefix(") ") else { return nil }
        return ListItem(marker: "\(digits).", text: String(after.dropFirst(2)), depth: depth)
    }

    private static func isTableRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("|") && trimmed.contains("-")
            && trimmed.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ row: String) -> [String] {
        var parts = row.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        if parts.first == "" { parts.removeFirst() }
        if parts.last == "" { parts.removeLast() }
        return parts
    }
}

/// The space between a paragraph's or a list item's lines.
private let lineGap: CGFloat = 3
/// The gap between list items.
private let itemGap: CGFloat = Space.s1 + 2
/// The bar at a quote's left edge.
private let quoteBar: CGFloat = 3
/// About one character of body text, and the most a table's column asks for before it wraps.
private let characterWidth: CGFloat = 7
private let columnWidth: CGFloat = 240

private struct MarkdownBlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case .paragraph(let text):
            inline(text).lineSpacing(lineGap).fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            inline(text)
                .coreFont(
                    size: level <= 1 ? MacTextSize.large : level == 2 ? MacTextSize.title : MacTextSize.body,
                    weight: .semibold
                )
                .padding(.top, level <= 2 ? Space.s1 : 0)
        case .list(let items):
            VStack(alignment: .leading, spacing: itemGap) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                        Text(item.marker).foregroundStyle(GlassInk.tertiary)
                            .frame(minWidth: Space.s3, alignment: .trailing)
                        inline(item.text).lineSpacing(lineGap).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.depth) * Space.s4)
                }
            }
        case .quote(let text):
            HStack(spacing: Space.s3) {
                coreShape(1).fill(GlassInk.tertiary).frame(width: quoteBar)
                inline(text).foregroundStyle(GlassInk.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .code(_, let code):
            CodeBlock(code: code)
        case .table(let header, let rows):
            // Wider than its place, it scrolls sideways: squeezed, a sentence ran down a column eight characters wide
            // (2027-01-01 walk).
            let least = MarkdownBlock.tableWidth(header: header, rows: rows)
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: Space.s4, verticalSpacing: Space.s2) {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                            inline(cell).coreFont(size: MacTextSize.detail, weight: .semibold)
                                .foregroundStyle(GlassInk.secondary)
                        }
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in inline(cell) }
                        }
                    }
                }
                .padding(Space.s3)
                .coreWell(radius: Radius.control)
                .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in max(width, least) }
            }
            .scrollIndicators(.visible)
        case .rule:
            Color.clear.frame(height: Space.s2)
        }
    }

    /// Bold, italics, `code` and links inside a line; plain text if it doesn't parse.
    private func inline(_ text: String) -> Text { Text(MarkdownBlock.inlineText(text)) }
}

extension MarkdownBlock {
    /// The narrowest a table is drawn before it scrolls: each column as wide as its longest cell, a long one no less
    /// than a readable line.
    // ponytail: guessed from the character count, measure the cells if a table still squeezes.
    static func tableWidth(header: [String], rows: [[String]]) -> CGFloat {
        let all = [header] + rows
        let columns = all.map(\.count).max() ?? 0
        let widths = (0..<columns).map { column in
            let longest = all.compactMap { $0.indices.contains(column) ? $0[column].count : nil }.max() ?? 0
            return min(CGFloat(longest) * characterWidth, columnWidth)
        }
        return widths.reduce(0, +) + CGFloat(max(columns - 1, 0)) * Space.s4 + Space.s3 * 2
    }

    /// The parsed line. A link to a file (an agent's `[README.md](file:///…)` or a bare path) opens nothing here,
    /// so it reads as `code`, like the paths around it.
    static func inlineText(_ text: String) -> AttributedString {
        var parsed =
            (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in parsed.runs {
            guard let link = run.link, !["http", "https", "mailto"].contains(link.scheme ?? "") else { continue }
            parsed[run.range].link = nil
            parsed[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(.code)
        }
        return parsed
    }
}

/// A code block: monospaced, scrolls sideways, and a Copy button while the pointer is over it.
private struct CodeBlock: View {
    let code: String
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        ScrollView(.horizontal) {
            Text(code).coreFont(size: MacTextSize.detail, design: .monospaced).foregroundStyle(GlassInk.primary)
                .padding(Space.s3)
        }
        // Shown, so a line that runs on says it can be scrolled to (2027-01-01 walk).
        .scrollIndicators(.visible)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell(radius: Radius.control)
        .overlay(alignment: .topTrailing) {
            #if os(macOS)
            CoreIconButton(symbol: copied ? "checkmark" : "doc.on.doc", label: copied ? "Copied" : "Copy the code") {
                CoreClipboard.copy(code)
                copied = true
            }
            .padding(Space.s1)
            .opacity(hovering || copied ? 1 : 0)
            #endif
        }
        .onHover { hovering = $0 }
        .onChange(of: hovering) { _, now in if !now { copied = false } }
    }
}
