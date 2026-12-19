import SwiftUI

/// One row of a command palette (⌘K): an icon tile, the title with its matched letters bold in the accent, and the
/// shortcut at the right; the selection is one quiet fill that glides between rows (`glide`). Optional, for a search
/// hit: `detail`, the line that matched under the title, its matched words (`marks`, character ranges) on the selection
/// fill; `trailing`, quiet words at the right (the folder); and `tile: false`, a plain glyph instead of the icon tile.
/// Without them it is the launcher's row as it always was.
public struct CoreCommandRow: View {
    /// A row's height without a detail line, and with one.
    public static let height: CGFloat = MacSize.controlLg + Space.s3
    public static let detailHeight: CGFloat = MacSize.controlLg + Space.s5 + Space.s1

    let symbol: String
    let hue: Hue
    let title: String
    let matched: [Int]
    let detail: String?
    let marks: [Range<Int>]
    let trailing: String
    let key: String
    let tile: Bool
    let on: Bool
    let glide: Namespace.ID
    @Environment(\.corePalette) private var palette

    public init(
        symbol: String, hue: Hue = .accent, title: String, matched: [Int] = [], detail: String? = nil,
        marks: [Range<Int>] = [], trailing: String = "", key: String = "", tile: Bool = true, on: Bool,
        glide: Namespace.ID
    ) {
        self.symbol = symbol
        self.hue = hue
        self.title = title
        self.matched = matched
        self.detail = detail
        self.marks = marks
        self.trailing = trailing
        self.key = key
        self.tile = tile
        self.on = on
        self.glide = glide
    }

    public var body: some View {
        HStack(spacing: Space.s3) {
            if tile {
                IconTile(symbol, hue: hue, size: MacSize.controlLg - Space.s1, bounce: false)
            } else {
                Image(systemName: symbol).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                    .frame(width: Space.s4).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Space.half) {
                titleText.lineLimit(1)
                if let detail {
                    Text(Self.marked(detail, marks)).coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: Space.s2)
            if !trailing.isEmpty {
                Text(trailing).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary).lineLimit(1)
            }
            if !key.isEmpty { CoreKeycap(key) }
        }
        .foregroundStyle(GlassInk.primary)
        .padding(.horizontal, Space.s2)
        .frame(height: detail == nil ? Self.height : Self.detailHeight)
        // One quiet fill that glides between rows, no outline.
        .background { CoreSelectionFill(selected: on, id: "selection", glide: glide) }
        .contentShape(coreShape(Radius.control))
    }

    /// The matched letters in bold, in the accent.
    private var titleText: some View {
        var text = AttributedString(title)
        let count = text.characters.count
        for i in Set(matched) where i >= 0 && i < count {
            let at = text.characters.index(text.startIndex, offsetBy: i)
            let range = at..<text.characters.index(after: at)
            text[range].inlinePresentationIntent = .stronglyEmphasized
            text[range].foregroundColor = palette.accent.ink
        }
        return Text(text).coreFont(size: MacTextSize.headline, weight: .medium)
    }

    /// How a marked range is drawn: on the selection fill (a search match), or underlined (a link in a line).
    public enum MarkStyle: Sendable { case fill, underline }

    /// `line` with each range in `marks` (characters) semibold: on the selection fill, as a `<mark>`, or underlined in the
    /// secondary ink, as a link reads in a line of text. Ranges outside the line are dropped.
    nonisolated public static func marked(
        _ line: String, _ marks: [Range<Int>], style: MarkStyle = .fill
    ) -> AttributedString {
        var text = AttributedString(line)
        let count = text.characters.count
        for mark in marks {
            let lower = max(0, mark.lowerBound)
            let upper = min(count, mark.upperBound)
            guard lower < upper else { continue }
            let start = text.characters.index(text.startIndex, offsetBy: lower)
            let end = text.characters.index(text.startIndex, offsetBy: upper)
            text[start..<end].inlinePresentationIntent = .stronglyEmphasized
            switch style {
            case .fill:
                text[start..<end].foregroundColor = GlassInk.primary
                text[start..<end].backgroundColor = GlassInk.selection
            case .underline:
                text[start..<end].foregroundColor = GlassInk.secondary
                text[start..<end].underlineStyle = .single
            }
        }
        return text
    }
}
