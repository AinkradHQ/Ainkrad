import SwiftUI

/// A card's rows beside a small live picture of what they change (Settings, Ahmed 2026-12-14): the rows at the left,
/// the picture at the right in a fixed column; under the rows when the width offered is narrower than `stackBelow`.
/// The width comes from the proposal, never from measuring itself.
public struct CorePreviewSplit<Rows: View, Preview: View>: View {
    let rows: Rows
    let preview: Preview

    public init(@ViewBuilder rows: () -> Rows, @ViewBuilder preview: () -> Preview) {
        self.rows = rows()
        self.preview = preview()
    }

    public var body: some View {
        PreviewSplitLayout {
            VStack(alignment: .leading, spacing: 0) { rows }
            CorePreviewWell { preview }
        }
    }
}

/// Side by side from `stackBelow` of offered width, else stacked.
struct PreviewSplitLayout: Layout {
    /// The picture's column.
    static let column: CGFloat = Space.s8 * 6 + Space.s2
    /// Narrower than this, the picture moves under the rows.
    static let stackBelow: CGFloat = Space.s8 * 18 + Space.s6
    static let gapSide = Space.s6
    static let gapStacked = Space.s2
    /// How far below the rows' top the picture starts, side by side: level with the first row's words.
    static let pictureDrop = Space.s1

    static func side(_ width: CGFloat?) -> Bool { (width ?? .infinity) >= stackBelow }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? Self.stackBelow
        if Self.side(proposal.width) {
            let rows = subviews[0].sizeThatFits(.init(width: width - Self.column - Self.gapSide, height: nil))
            let picture = subviews[1].sizeThatFits(.init(width: Self.column, height: nil))
            // The picture sits `pictureDrop` lower than the rows' top, so the card holds that too.
            return CGSize(width: width, height: max(rows.height, picture.height + Self.pictureDrop))
        }
        let rows = subviews[0].sizeThatFits(.init(width: width, height: nil))
        let picture = subviews[1].sizeThatFits(.init(width: width, height: nil))
        return CGSize(width: width, height: rows.height + Self.gapStacked + picture.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        if Self.side(bounds.width) {
            let rowsWidth = bounds.width - Self.column - Self.gapSide
            subviews[0].place(
                at: bounds.origin, proposal: .init(width: rowsWidth, height: nil))
            subviews[1].place(
                at: CGPoint(x: bounds.maxX - Self.column, y: bounds.minY + Self.pictureDrop),
                proposal: .init(width: Self.column, height: nil))
        } else {
            let rows = subviews[0].sizeThatFits(.init(width: bounds.width, height: nil))
            subviews[0].place(at: bounds.origin, proposal: .init(width: bounds.width, height: nil))
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + rows.height + Self.gapStacked),
                proposal: .init(width: bounds.width, height: nil))
        }
    }
}

/// The quiet well a small live picture sits in: a darker inset, rounded, its content centred. Pictures inside move only
/// by fades and short eases, and never loop.
public struct CorePreviewWell<Content: View>: View {
    let content: Content

    static var minHeight: CGFloat { Space.s8 * 2 + Space.s6 }
    /// How long a picture's words take to swap.
    public nonisolated static var swap: Double { 0.2 }

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        VStack(spacing: Space.s2) { content }
            .coreFont(size: MacTextSize.meta)
            .foregroundStyle(GlassInk.tertiary)
            .padding(Space.s3)
            .frame(maxWidth: .infinity, minHeight: Self.minHeight)
            .background(GlassInk.stage, in: coreShape(Radius.cardMac))
            .clipShape(coreShape(Radius.cardMac))
            .accessibilityHidden(true)
    }
}

/// Words in a picture that swap in place when they change: a fade and a 4 pt rise; Reduce Motion fades.
public struct CoreSwapText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduce

    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(verbatim: text).lineLimit(1)
            .id(text)
            .transition(reduce ? .opacity : .opacity.combined(with: .offset(y: Space.s1)))
            .animation(Motion.out(CorePreviewWell<EmptyView>.swap), value: text)
    }
}

/// A quiet note under a picture: an optional square, then words.
public struct CorePreviewNote: View {
    let text: String
    let dot: Color?

    public init(_ text: String, dot: Color? = nil) {
        self.text = text
        self.dot = dot
    }

    public var body: some View {
        HStack(spacing: Space.s1h) {
            if let dot { StatusDot(color: dot, size: Space.s1h) }
            CoreSwapText(text)
        }
        .coreFont(size: MacTextSize.meta)
        .foregroundStyle(GlassInk.tertiary)
    }
}

/// A small tile with a glyph, as the pictures draw a Core, a Mac or an agent.
public struct CorePreviewTile: View {
    let symbol: String

    public nonisolated static let size = Space.s6

    public init(symbol: String) { self.symbol = symbol }

    public var body: some View {
        Image(systemName: symbol).coreFont(size: MacTextSize.detail, weight: .semibold)
            .foregroundStyle(GlassInk.secondary)
            .frame(width: Self.size, height: Self.size)
            .background(GlassInk.well, in: coreShape(Radius.chip))
            .contentTransition(.opacity)
    }
}
