import SwiftUI

/// One thing to act on or wait for, as a row with a tile: "Use the link you copied" with its button, "Waiting for the
/// machine…" with a breathing tile, or "linux-box joined" in green. It rises in when it appears.
public struct CoreSuggestion<Detail: View, Trailing: View>: View {
    public enum Look: Sendable {
        /// An offer: an accent tile and a lifted row.
        case offer
        /// Something on its way: a quiet tile that breathes.
        case waiting
        /// Done: a green tile.
        case done
    }

    let symbol: String
    let title: String
    let look: Look
    let detail: Detail
    let trailing: Trailing
    @Environment(\.corePalette) private var palette
    @State private var shown = false

    public init(
        symbol: String, title: String, look: Look = .offer, @ViewBuilder detail: () -> Detail,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.symbol = symbol
        self.title = title
        self.look = look
        self.detail = detail()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: Space.s3) {
            Image(systemName: symbol).coreFont(size: MacTextSize.title, weight: .semibold)
                .foregroundStyle(glyph)
                .frame(width: 36, height: 36)
                .background(tile, in: coreShape(Radius.control))
                .coreBreathing(look == .waiting)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).coreFont(size: MacTextSize.body, weight: .semibold)
                detail.coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(Space.s3)
        .background(look == .offer ? GlassInk.selection : GlassInk.well, in: coreShape(Radius.cardMac))
        .overlay {
            if look == .offer { coreShape(Radius.cardMac).strokeBorder(GlassInk.wellEdge.opacity(0.5), lineWidth: 1) }
        }
        .coreRise(shown, 0)
        .onAppear { shown = true }
        .accessibilityElement(children: .contain)
    }

    private var tile: Color {
        switch look {
        case .offer: palette.accent.buttonFill
        case .waiting: GlassInk.well
        case .done: GlassInk.green.opacity(0.16)
        }
    }

    private var glyph: Color {
        switch look {
        case .offer: palette.accent.buttonInk
        case .waiting: GlassInk.live
        case .done: GlassInk.green
        }
    }
}

extension CoreSuggestion where Detail == Text, Trailing == EmptyView {
    public init(symbol: String, title: String, detail: String, look: Look = .offer) {
        self.init(symbol: symbol, title: title, look: look) {
            Text(detail)
        } trailing: {
            EmptyView()
        }
    }
}

extension CoreSuggestion where Detail == Text {
    public init(
        symbol: String, title: String, detail: String, look: Look = .offer, @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(symbol: symbol, title: title, look: look) {
            Text(detail)
        } trailing: {
            trailing()
        }
    }
}

/// A search in progress, as a quiet row: three bars that brighten and dim in a wave, and what is being looked for.
/// Reduce Motion: the bars breathe together.
public struct CoreSearching: View {
    let text: String

    public init(_ text: String) { self.text = text }

    public var body: some View {
        HStack(spacing: Space.s3) {
            HStack(spacing: 3) {
                // A wave on Core Animation (`BreathingDot`): a SwiftUI loop re-rendered the window every frame.
                ForEach(0..<3, id: \.self) { i in
                    #if os(macOS)
                    BreathingDot(color: GlassInk.tertiary, radius: 1, period: 1.2, behind: 0.15 * Double(i))
                        .frame(width: 4, height: 12)
                    #else
                    coreShape(1).fill(GlassInk.tertiary).frame(width: 4, height: 12)
                    #endif
                }
            }
            .coreBreathingUnderReduceMotion()
            .accessibilityHidden(true)
            Text(text).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.s3).frame(height: 40)
        .background(GlassInk.well, in: coreShape(Radius.control))
    }
}

extension View {
    /// Breathes only under Reduce Motion: opacity, the stand-in for a busy loop that doesn't move then.
    func coreBreathingUnderReduceMotion() -> some View { modifier(ReducedBreathing()) }
}

private struct ReducedBreathing: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View { content.coreBreathing(reduce) }
}
