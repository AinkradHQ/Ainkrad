import AinkradUI
import AppKit

/// Draws the decorations behind the text: code panels and quote wells, table rows, checkboxes and bullets, the rule's
/// three squares, images with their captions, inline code, diff wells and the Outline's jump flash. Everything is
/// measured from the layout at draw time, so it follows the text exactly.
@MainActor
extension EditorTextView {
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let style else { return }
        for well in lineWellDecorations { drawLineWell(well.range, kind: well.kind, indent: well.indent, style: style) }
        if let flash = jumpFlash { drawFlash(flash, style: style) }
        for decoration in decorations { draw(decoration, style: style, dirty: rect) }
    }

    private func draw(_ decoration: Decoration, style s: EditorStyle, dirty: NSRect) {
        switch decoration {
        case .codePanel(let range, let lang):
            guard let box = box(of: range) else { return }
            let panel = NSRect(
                x: columnX, y: box.minY - s.wellPadV, width: columnWidth, height: box.height + s.wellPadV * 2)
            guard panel.intersects(dirty) else { return }
            fill(panel, s.codeWell, radius: Radius.control)
            if !lang.isEmpty {
                let attributes: [NSAttributedString.Key: Any] = [.font: s.langFont, .foregroundColor: s.ink3]
                let size = (lang as NSString).size(withAttributes: attributes)
                (lang as NSString).draw(
                    at: NSPoint(x: panel.maxX - size.width - Space6.langInset, y: panel.minY + Space6.langInset - 2),
                    withAttributes: attributes)
            }
        case .quote(let range):
            guard let box = box(of: range) else { return }
            let well = NSRect(x: columnX, y: box.minY, width: columnWidth, height: box.height)
            fill(well.insetBy(dx: 0, dy: -s.quotePadV), s.well, radius: Radius.control)
        case .row(let range):
            guard let box = box(of: range) else { return }
            let well = NSRect(x: columnX, y: box.minY, width: columnWidth, height: box.height)
            fill(well.insetBy(dx: 0, dy: -s.rowPadV), s.well, radius: Radius.control)
        case .checkbox(let range, let done, let indent):
            guard let line = firstLine(of: range) else { return }
            let side = s.checkbox
            let frame = NSRect(x: columnX + indent, y: line.midY - side / 2, width: side, height: side)
            drawCheckbox(frame, done: done, style: s)
        case .bullet(let range, let indent):
            guard let line = firstLine(of: range) else { return }
            let d: CGFloat = 5
            let dot = NSRect(
                x: columnX + indent + (s.listIndent - d) / 2 - 3, y: line.midY - d / 2, width: d, height: d)
            fill(dot, s.ink3, radius: d / 2 - 1)
        case .rule(let range):
            guard let line = firstLine(of: range) else { return }
            let side: CGFloat = 4
            for i in -1...1 {
                let x = columnX + columnWidth / 2 + CGFloat(i) * Space6.ruleStep - side / 2
                fill(NSRect(x: x, y: line.midY - side / 2, width: side, height: side), s.ink3, radius: 1)
            }
        case .image(let range, let url, let alt, let height):
            guard let line = firstLine(of: range) else { return }
            let width = min(columnWidth, 680)
            let frame = NSRect(x: columnX, y: line.minY, width: width, height: height)
            if let image = images.image(for: url) {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: frame, xRadius: Radius.cardMac, yRadius: Radius.cardMac).addClip()
                image.draw(
                    in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            } else {
                fill(frame, s.well, radius: Radius.cardMac)
            }
            if !alt.isEmpty {
                (alt as NSString).draw(
                    at: NSPoint(x: columnX, y: frame.maxY + Space6.caption),
                    withAttributes: [.font: s.captionFont, .foregroundColor: s.ink3])
            }
        case .inlineCode(let range):
            for fragment in glyphRects(of: range) {
                let height = s.codeFont.pointSize + 7
                let pill = NSRect(
                    x: fragment.minX - 5, y: fragment.midY + 1.5 - height / 2, width: fragment.width + 10,
                    height: height)
                fill(pill, s.codeWell, radius: 5)
            }
        }
    }

    private func drawCheckbox(_ frame: NSRect, done: Bool, style s: EditorStyle) {
        let path = NSBezierPath(roundedRect: frame, xRadius: 4, yRadius: 4)
        if done {
            s.accent.setFill()
            path.fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: frame.minX + frame.width * 0.27, y: frame.midY + frame.height * 0.02))
            tick.line(to: NSPoint(x: frame.minX + frame.width * 0.43, y: frame.midY + frame.height * 0.18))
            tick.line(to: NSPoint(x: frame.minX + frame.width * 0.74, y: frame.midY - frame.height * 0.17))
            tick.lineWidth = 1.8
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            NSColor.white.setStroke()
            tick.stroke()
        } else {
            s.well.setFill()
            path.fill()
            let edge = NSBezierPath(roundedRect: frame.insetBy(dx: 0.75, dy: 0.75), xRadius: 3.5, yRadius: 3.5)
            edge.lineWidth = 1.5
            s.track.setStroke()
            edge.stroke()
        }
    }

    private func drawLineWell(_ range: NSRange, kind: LoreLineWell, indent: CGFloat, style s: EditorStyle) {
        guard let box = box(of: range) else { return }
        let x = columnX + indent
        let frame = NSRect(x: x, y: box.minY - 2, width: columnX + columnWidth - x, height: box.height + 4)
        fill(frame, kind == .added ? Self.addedWell : Self.removedWell, radius: Radius.chip)
    }

    private func drawFlash(_ flash: JumpFlash, style s: EditorStyle) {
        guard let box = box(of: flash.range) else { return }
        let t = min(1, max(0, (Date.now.timeIntervalSince(flash.start) - 0.72) / 0.48))
        let color = s.selection.blended(withFraction: t, of: s.well) ?? s.well
        let frame = NSRect(
            x: columnX - Space.s2h, y: box.minY - 2, width: columnWidth + Space.s2h * 2, height: box.height + 4)
        fill(frame, color, radius: Radius.control)
    }

    // MARK: Geometry

    /// The column's left edge and width, in view coordinates.
    var columnX: CGFloat { textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0) }
    var columnWidth: CGFloat { (textContainer?.size.width ?? 0) - (textContainer?.lineFragmentPadding ?? 0) * 2 }

    /// The lines of `range` without the spacing above and below them, in view coordinates.
    func box(of range: NSRange) -> NSRect? {
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        let chars = clamped.length > 0 ? clamped : NSRange(location: min(range.location, storage.length - 1), length: 1)
        let glyphs = layoutManager.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        var union = NSRect.null
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in union = union.union(rect) }
        _ = textContainer
        guard !union.isNull else { return nil }
        let first = storage.attribute(.paragraphStyle, at: chars.location, effectiveRange: nil) as? NSParagraphStyle
        let last =
            storage.attribute(.paragraphStyle, at: NSMaxRange(chars) - 1, effectiveRange: nil) as? NSParagraphStyle
        union.origin.y += first?.paragraphSpacingBefore ?? 0
        union.size.height -= (first?.paragraphSpacingBefore ?? 0) + (last?.paragraphSpacing ?? 0)
        return union.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// The first line of `range`, without its spacing.
    func firstLine(of range: NSRange) -> NSRect? {
        box(of: NSRange(location: range.location, length: min(1, max(range.length, 1))))
    }

    /// The tight rects of the glyphs in `range`, one per line, in view coordinates.
    func glyphRects(of range: NSRange) -> [NSRect] {
        guard let layoutManager, let textContainer, let storage = textStorage else { return [] }
        // Decorations can be one change behind the text until the next restyle: only what is still there is drawn.
        let chars = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard chars.length > 0 else { return [] }
        let glyphs = layoutManager.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
        var out: [NSRect] = []
        layoutManager.enumerateEnclosingRects(
            forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer
        ) { rect, _ in out.append(rect.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y)) }
        return out
    }

    private func fill(_ rect: NSRect, _ color: NSColor, radius: CGFloat) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    // The diff wells (the mockup's --addf / --delf): night and day.
    static let addedWell = NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 51 / 255, green: 217 / 255, blue: 115 / 255, alpha: 0.13)
            : NSColor(srgbRed: 23 / 255, green: 128 / 255, blue: 56 / 255, alpha: 0.1)
    }
    static let removedWell = NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 97 / 255, blue: 102 / 255, alpha: 0.13)
            : NSColor(srgbRed: 230 / 255, green: 51 / 255, blue: 42 / 255, alpha: 0.09)
    }
}

extension Space6 {
    /// The language tag's inset from the panel's top-right corner.
    static let langInset: CGFloat = 10
    /// The rule's squares, centre to centre.
    static let ruleStep: CGFloat = 14
}
