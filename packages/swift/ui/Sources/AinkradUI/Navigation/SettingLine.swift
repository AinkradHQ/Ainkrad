import SwiftUI

/// One setting in a card (Settings, Ahmed 2026-12-14): an optional icon tile, the name and a quiet line under it, and
/// its control at the right. The row brightens on hover and never shifts; when the card is too narrow for the words and
/// the control side by side, the control moves under the words. `sub` may be a `Text` built from parts (a status dot and
/// words), so the line can carry a state.
public struct CoreSettingLine<Sub: View, Trailing: View>: View {
    let title: String?
    let symbol: String?
    let mark: String?
    let sub: Sub
    let trailing: Trailing
    @State private var hover = false

    /// A row's least height: a two-line row with a control beside it.
    public static var minHeight: CGFloat { Space.s8 + Space.s4 }

    /// The narrowest the words get before the control moves under them.
    static var wordsMin: CGFloat { Space.s8 * 6 }

    public init(
        _ title: String?, symbol: String? = nil, mark: String? = nil, @ViewBuilder sub: () -> Sub,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.symbol = symbol
        self.mark = mark
        self.sub = sub()
        self.trailing = trailing()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s3) {
                tile
                words.frame(minWidth: Self.wordsMin, maxWidth: .infinity, alignment: .leading)
                trailing.fixedSize()
            }
            VStack(alignment: .leading, spacing: Space.s2) {
                HStack(spacing: Space.s3) {
                    tile
                    words.frame(maxWidth: .infinity, alignment: .leading)
                }
                trailing
            }
        }
        .padding(Space.s2)
        .frame(minHeight: Self.minHeight)
        .background(hover ? GlassInk.well : .clear, in: coreShape(Radius.control))
        .padding(.horizontal, -Space.s2)
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
    }

    @ViewBuilder private var tile: some View {
        if let symbol { IconTile(symbol, hue: .slate, mark: mark) } else if let mark { CoreMarkTile(mark) }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(verbatim: title).coreFont(size: MacTextSize.body, weight: .medium).lineLimit(1)
                    .foregroundStyle(GlassInk.primary)
                    .help(title)
            }
            sub.coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
        }
    }
}

extension CoreSettingLine where Sub == Text? {
    /// A row whose line is plain words, or none.
    public init(
        _ title: String?, sub: String? = nil, symbol: String? = nil, mark: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(title, symbol: symbol, mark: mark, sub: { sub.map { Text(verbatim: $0) } }, trailing: trailing)
    }
}

extension CoreSettingLine where Sub == Text?, Trailing == EmptyView {
    public init(_ title: String?, sub: String? = nil, symbol: String? = nil) {
        self.init(title, sub: sub, symbol: symbol) { EmptyView() }
    }
}

/// A state in a setting's line: a square dot and the words, never colour alone.
public struct CoreStatusLine: View {
    let text: String
    let color: Color
    let breathe: Bool

    public init(_ text: String, color: Color, breathe: Bool = false) {
        self.text = text
        self.color = color
        self.breathe = breathe
    }

    public var body: some View {
        HStack(spacing: Space.s1h) {
            StatusDot(color: color, size: StatusDot.small, breathe: breathe ? Motion.tick : nil)
            Text(verbatim: text).lineLimit(1).truncationMode(.tail).help(text)
        }
    }
}
