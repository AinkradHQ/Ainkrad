import AppKit

/// Something drawn behind the text (`EditorTextView.drawBackground`): wells, boxes, bullets, the rule's squares,
/// images. Ranges are characters; the drawing measures them from the layout at draw time.
enum Decoration: Equatable {
    case codePanel(NSRange, lang: String)
    case quote(NSRange)
    case row(NSRange)
    case checkbox(NSRange, done: Bool, indent: CGFloat)
    case bullet(NSRange, indent: CGFloat)
    case rule(NSRange)
    case image(NSRange, url: String, alt: String, height: CGFloat)
    case inlineCode(NSRange)
}

/// What the live preview needs besides the text: which lines show their Markdown, the link under the pointer,
/// whether a link's note exists, the column width (tables, images) and the images' sizes.
@MainActor
struct StyleInput {
    var reveal: Set<Int> = []
    var hover: NSRange?
    var exists: (String) -> Bool = { _ in true }
    var width: CGFloat = 680
    var imageAspect: (String) -> CGFloat? = { _ in nil }
    /// The picture at this URL couldn't be loaded: its line stays text.
    var imageFailed: (String) -> Bool = { _ in false }
}

/// Styles a note's text storage for the live preview. Attributes only: the text itself is never changed, so every
/// offset Core, Undo and the links hold stays right. Markdown off the caret line is hidden with a near-zero font.
@MainActor
enum MarkdownStyler {
    // ponytail: restyles the whole note on each change; notes are pages, not books. Style only the visible lines if a
    // note ever grows past a few hundred kilobytes.
    static func style(
        _ storage: NSTextStorage, lines: [MarkdownLine], input: StyleInput, style s: EditorStyle
    ) -> [Decoration] {
        let ns = storage.string as NSString
        var out: [Decoration] = []
        storage.beginEditing()
        defer { storage.endEditing() }
        let all = NSRange(location: 0, length: storage.length)
        storage.setAttributes([.font: s.bodyFont, .foregroundColor: s.ink], range: all)
        let blocks = codeBlocks(lines)
        let columns = tableColumns(lines, ns: ns, style: s, width: input.width)

        var quoteStart = 0
        for (i, line) in lines.enumerated() {
            let shown = input.reveal.contains(i)
            let previous = i > 0 ? lines[i - 1] : nil
            let next = i + 1 < lines.count ? lines[i + 1] : nil
            var para = ParagraphSpec(height: s.lineHeight, font: s.bodyFont)
            para.before = gap(at: i, in: lines, style: s)

            switch line.kind {
            case .blank:
                para.height = shown ? s.lineHeight : s.blankHeight
            case .heading(let level, let marker):
                para.font = s.headingFont(level)
                para.height = s.headingLineHeight(level)
                add(storage, [.font: para.font], line.range)
                markup(storage, NSRange(location: line.range.location, length: marker), shown: shown, style: s)
            case .bullet(let indent, let marker):
                let depth = CGFloat(indent / 2) * s.listIndent
                para.indent = s.listIndent + depth
                markup(storage, NSRange(location: line.range.location, length: marker), shown: shown, style: s)
                if !shown { out.append(.bullet(line.range, indent: depth)) }
            case .task(let indent, let done, let marker):
                let depth = CGFloat(indent / 2) * s.listIndent
                let markerRange = NSRange(location: line.range.location, length: marker)
                if shown {
                    para.firstIndent = depth
                    para.indent = depth + size(ns.substring(with: markerRange), s.markerFont).width
                } else {
                    para.indent = s.taskIndent + depth
                    out.append(.checkbox(line.range, done: done, indent: depth))
                }
                if done { add(storage, [.foregroundColor: s.ink3], line.range) }
                markup(storage, markerRange, shown: shown, style: s)
            case .quote(let marker):
                para.indent = s.wellPadH
                para.tail = -s.wellPadH
                add(storage, [.foregroundColor: s.ink2], line.range)
                markup(storage, NSRange(location: line.range.location, length: marker), shown: shown, style: s)
                if previous.map({ if case .quote = $0.kind { false } else { true } }) ?? true {
                    para.before += s.quotePadV
                    quoteStart = line.range.location
                }
                if next.map({ if case .quote = $0.kind { false } else { true } }) ?? true {
                    para.after = s.quotePadV
                    out.append(.quote(NSRange(location: quoteStart, length: NSMaxRange(line.range) - quoteStart)))
                }
            case .fence, .code:
                let block = blocks.first { $0.lines.contains(i) }
                let open = block.map { b in b.lines.contains { input.reveal.contains($0) } } ?? true
                para.indent = s.wellPadH
                para.tail = -s.wellPadH
                para.height = s.codeLineHeight
                para.font = s.codeFont
                if case .fence = line.kind, !open {
                    hide(storage, line.full, style: s)
                    para.height = 1
                } else if case .fence = line.kind {
                    add(storage, [.font: s.markerFont, .foregroundColor: s.ink3], line.range)
                } else {
                    add(storage, [.font: s.codeFont], line.range)
                }
                if let block, block.lines.first == i {
                    para.before += s.wellPadV
                    out.append(.codePanel(block.range, lang: block.lang))
                }
                if let block, block.lines.last == i { para.after = s.wellPadV }
            case .tableRow(let header, let separator, let cells):
                para.font = header ? s.tableHeaderFont : s.tableFont
                para.height = (para.font.pointSize * 1.5).rounded()
                para.indent = s.rowPadH
                add(storage, [.font: para.font], line.range)
                if header { add(storage, [.foregroundColor: s.ink3], line.range) }
                if separator, !shown {
                    hide(storage, line.full, style: s)
                    para.height = 1
                    para.before = 0
                } else {
                    let pad = header ? s.rowPadV / 2 : s.rowPadV
                    para.before += pad
                    para.after = pad
                    if !header { out.append(.row(line.range)) }
                    if shown {
                        pipes(storage, line.range, cells: cells, style: s)
                    } else {
                        layoutCells(
                            storage, line: line.range, cells: cells, columns: columns, font: para.font,
                            color: header ? s.ink3 : s.ink, style: s)
                    }
                }
            case .rule:
                if !shown {
                    hide(storage, line.full, style: s)
                    para.height = s.ruleHeight
                    out.append(.rule(line.range))
                }
            case .image(let alt, let url):
                if !shown, !input.imageFailed(url) {
                    hide(storage, line.full, style: s)
                    let width = min(input.width, 680)
                    let picture = (input.imageAspect(url).map { width * $0 } ?? width * 0.3).rounded()
                    let caption = alt.isEmpty ? 0 : Space6.caption + (s.captionFont.pointSize * 1.5).rounded()
                    para.height = picture + caption
                    out.append(.image(line.range, url: url, alt: alt, height: picture))
                }
            case .paragraph:
                break
            }

            if line.hasInline, !(isSeparator(line) && !shown) {
                out += inline(storage, line: line, ns: ns, shown: shown, input: input, style: s)
            }
            add(storage, para.attributes, line.full.length > 0 ? line.full : line.range)
        }
        return out
    }

    // MARK: Spacing

    /// The gap above line `i`, as the mockup's block margins: blank lines between count toward it (they keep a small
    /// height of their own, so a note's blank lines don't open the page up).
    private static func gap(at i: Int, in lines: [MarkdownLine], style s: EditorStyle) -> CGFloat {
        let line = lines[i]
        if case .blank = line.kind { return 0 }
        var j = i - 1
        var blanks: CGFloat = 0
        while j >= 0, case .blank = lines[j].kind {
            blanks += s.blankHeight
            j -= 1
        }
        guard j >= 0 else { return 0 }
        return max(0, gap(before: line, after: lines[j], style: s) - blanks)
    }

    private static func gap(before line: MarkdownLine, after previous: MarkdownLine, style s: EditorStyle) -> CGFloat {
        switch (previous.kind, line.kind) {
        case (_, .heading(let level, _)) where level > 1: return s.headingGap(level)
        case (.bullet, .bullet), (.task, .task), (.bullet, .task), (.task, .bullet): return s.itemGap
        case (.quote, .quote), (.fence(_, true), _), (.code, _): return 0
        case (.tableRow, .tableRow): return s.rowGap
        default: return s.blockGap
        }
    }

    // MARK: Inline

    private static func inline(
        _ storage: NSTextStorage, line: MarkdownLine, ns: NSString, shown: Bool, input: StyleInput, style s: EditorStyle
    ) -> [Decoration] {
        var out: [Decoration] = []
        let spans = MarkdownInline.spans(in: ns, range: line.range)
        // A link being typed (`[[har`): its brackets are Markdown too.
        if shown {
            var from = line.range.location
            while from < NSMaxRange(line.range) {
                let open = ns.range(of: "[[", range: NSRange(location: from, length: NSMaxRange(line.range) - from))
                guard open.location != NSNotFound else { break }
                if !spans.contains(where: { NSLocationInRange(open.location, $0.range) }) {
                    markup(storage, open, shown: true, style: s)
                }
                from = NSMaxRange(open)
            }
        }
        for span in spans {
            let hovered = input.hover.map { NSIntersectionRange($0, span.range).length > 0 } ?? false
            switch span.kind {
            case .bold:
                let base = storage.attribute(.font, at: span.content.location, effectiveRange: nil) as? NSFont
                let font = base.map { NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask) } ?? s.boldFont
                add(storage, [.font: font], span.content)
            case .code:
                add(storage, [.font: s.codeFont], span.content)
                out.append(.inlineCode(span.content))
            case .wikilink(let target):
                let exists = input.exists(target)
                add(
                    storage,
                    [
                        .font: exists ? s.linkFont : s.missingLinkFont,
                        .foregroundColor: exists ? s.ink : s.ink3,
                        .underlineStyle: exists
                            ? NSUnderlineStyle.single.rawValue
                            : NSUnderlineStyle.single.union(.patternDash).rawValue,
                        .underlineColor: s.ink3,
                        .loreLink: target,
                    ], span.content)
                add(storage, [.loreLink: target], span.range)
            case .placeholder:
                add(storage, [.foregroundColor: s.ink3, .lorePlaceholder: true], span.range)
            }
            for m in span.markers { markup(storage, m, shown: shown || hovered, style: s) }
        }
        return out
    }

    // MARK: Tables

    /// Each table's column starts, by its first line: widths in proportion to the widest cell, across the column.
    private static func tableColumns(
        _ lines: [MarkdownLine], ns: NSString, style s: EditorStyle, width: CGFloat
    ) -> [Int: [CGFloat]] {
        var out: [Int: [CGFloat]] = [:]
        var start: Int?
        var widths: [CGFloat] = []
        func close() {
            guard let begin = start, !widths.isEmpty else { return }
            let padded = widths.map { $0 + s.rowPadH * 2 }
            let total = padded.reduce(0, +)
            let scale = max(1, width / max(total, 1))
            var x: CGFloat = s.rowPadH
            var starts: [CGFloat] = []
            for w in padded {
                starts.append(x)
                x += w * scale
            }
            out[begin] = starts
        }
        for (i, line) in lines.enumerated() {
            guard case .tableRow(let header, let separator, let cells) = line.kind else {
                close()
                start = nil
                widths = []
                continue
            }
            if start == nil { start = line.range.location }
            if separator { continue }
            let font = header ? s.tableHeaderFont : s.tableFont
            for (j, cell) in cells.enumerated() {
                let w = size(LoreMarkdown.plain(ns.substring(with: cell)), font).width
                if j < widths.count { widths[j] = max(widths[j], w) } else { widths.append(w) }
            }
            if i == lines.count - 1 { close() }
        }
        return out
    }

    /// Hides the pipes and moves each cell to its column with kerning after its last character.
    private static func layoutCells(
        _ storage: NSTextStorage, line: NSRange, cells: [NSRange], columns: [Int: [CGFloat]], font: NSFont,
        color: NSColor, style s: EditorStyle
    ) {
        hide(storage, line, style: s)
        for cell in cells { add(storage, [.font: font, .foregroundColor: color], cell) }
        guard let starts = tableStarts(line.location, columns) else { return }
        for (j, cell) in cells.enumerated() where cell.length > 0 && j + 1 < min(cells.count, starts.count) {
            let shownWidth = storage.attributedSubstring(from: cell).size().width
            let kern = max(Space6.cellGap, starts[j + 1] - starts[j] - shownWidth)
            add(storage, [.kern: kern], NSRange(location: NSMaxRange(cell) - 1, length: 1))
        }
    }

    private static func tableStarts(_ location: Int, _ columns: [Int: [CGFloat]]) -> [CGFloat]? {
        columns.filter { $0.key <= location }.max { $0.key < $1.key }?.value
    }

    private static func pipes(_ storage: NSTextStorage, _ line: NSRange, cells: [NSRange], style s: EditorStyle) {
        var cursor = line.location
        for cell in cells + [NSRange(location: NSMaxRange(line), length: 0)] {
            if cell.location > cursor {
                add(storage, [.foregroundColor: s.ink3], NSRange(location: cursor, length: cell.location - cursor))
            }
            cursor = NSMaxRange(cell)
        }
    }

    // MARK: Code blocks

    struct CodeBlock {
        let lines: [Int]
        let range: NSRange
        let lang: String
    }

    static func codeBlocks(_ lines: [MarkdownLine]) -> [CodeBlock] {
        var out: [CodeBlock] = []
        var current: [Int] = []
        var lang = ""
        for (i, line) in lines.enumerated() {
            switch line.kind {
            case .fence(let l, true):
                current = [i]
                lang = l
            case .code: if !current.isEmpty { current.append(i) }
            case .fence(_, false):
                current.append(i)
                out.append(block(current, lines, lang))
                current = []
            default: break
            }
        }
        if !current.isEmpty { out.append(block(current, lines, lang)) }
        return out
    }

    private static func block(_ indices: [Int], _ lines: [MarkdownLine], _ lang: String) -> CodeBlock {
        let first = lines[indices[0]].range.location
        let last = NSMaxRange(lines[indices[indices.count - 1]].range)
        return CodeBlock(lines: indices, range: NSRange(location: first, length: last - first), lang: lang)
    }

    // MARK: Helpers

    private static func isSeparator(_ line: MarkdownLine) -> Bool {
        if case .tableRow(_, true, _) = line.kind { true } else { false }
    }

    private static func markup(_ storage: NSTextStorage, _ range: NSRange, shown: Bool, style s: EditorStyle) {
        guard range.length > 0 else { return }
        if shown {
            add(storage, [.font: s.markerFont, .foregroundColor: s.ink3], range)
        } else {
            hide(storage, range, style: s)
        }
    }

    static func hide(_ storage: NSTextStorage, _ range: NSRange, style s: EditorStyle) {
        guard range.length > 0 else { return }
        add(storage, [.font: s.hiddenFont, .foregroundColor: NSColor.clear, .kern: 0], range)
    }

    private static func add(_ storage: NSTextStorage, _ attributes: [NSAttributedString.Key: Any], _ range: NSRange) {
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard clamped.length > 0 else { return }
        storage.addAttributes(attributes, range: clamped)
    }

    static func size(_ text: String, _ font: NSFont) -> CGSize {
        (text as NSString).size(withAttributes: [.font: font])
    }
}

/// The few spacings the styler adds that AinkradUI's scale names differently.
enum Space6 {
    /// Between an image and its caption.
    static let caption: CGFloat = 6
    /// The least room between two table cells, if a column is narrower than its text.
    static let cellGap: CGFloat = 8
}

/// One line's paragraph: a fixed line height with the text centred in it, as CSS line-height does.
struct ParagraphSpec {
    var height: CGFloat
    var font: NSFont
    var before: CGFloat = 0
    var after: CGFloat = 0
    var indent: CGFloat = 0
    var firstIndent: CGFloat?
    var tail: CGFloat = 0

    var attributes: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = height
        p.maximumLineHeight = height
        p.paragraphSpacingBefore = before
        p.paragraphSpacing = after
        p.headIndent = indent
        p.firstLineHeadIndent = firstIndent ?? indent
        p.tailIndent = tail
        let natural = font.ascender - font.descender
        return [.paragraphStyle: p, .baselineOffset: max(0, (height - natural) / 2 - 1)]
    }
}

extension NSAttributedString.Key {
    /// A wikilink's target, on the whole `[[…]]`.
    static let loreLink = NSAttributedString.Key("loreLink")
    /// A template's `{{placeholder}}`.
    static let lorePlaceholder = NSAttributedString.Key("lorePlaceholder")
}
