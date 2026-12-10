import SwiftUI

/// What a sign-in sensor is doing (`CoreSensorTile`).
public enum CoreSensorState: Hashable, Sendable {
    case listening
    case refused
    case accepted
}

/// The tile a sign-in sensor lives in (Touch ID on the lock screen): a large rounded glass tile whose rounded halos
/// spread while it listens, that turns amber and nudges when it refuses, and green with a check when it accepts.
/// `content` is the reader itself (the system's Touch ID view) or a glyph.
public struct CoreSensorTile<Content: View>: View {
    let state: CoreSensorState
    let size: CGFloat
    /// Counts refusals: each one nudges the tile again.
    let refusals: Int
    let content: Content
    @Environment(\.corePalette) private var palette

    public init(_ state: CoreSensorState, refusals: Int = 0, size: CGFloat = 132, @ViewBuilder content: () -> Content) {
        self.state = state
        self.refusals = refusals
        self.size = size
        self.content = content()
    }

    private var radius: CGFloat { size * 0.21 }

    public var body: some View {
        ZStack {
            ForEach(0..<2, id: \.self) { i in Halo(radius: radius, delay: Double(i) * 1.6, on: state == .listening) }
            // The system's Touch ID view fills what it gets: a fifth of the tile each side keeps it off the edge.
            content
                .opacity(state == .accepted ? 0 : 1)
                .padding(size * 0.2)
                .frame(width: size, height: size)
                .coreFrame(radius: radius)
                .overlay { coreShape(radius).fill(tint) }
                .overlay {
                    if state == .accepted {
                        Image(systemName: "checkmark").coreFont(size: size * 0.36, weight: .semibold)
                            .foregroundStyle(palette.tone(.positive))
                            .transition(.scale(scale: 0.7).combined(with: .opacity))
                    }
                }
                .coreShake(refusals)
        }
        .frame(width: size, height: size)
        .coreAnimation(Motion.out(Motion.move), value: state)
    }

    private var tint: Color {
        switch state {
        case .listening: .clear
        case .refused: palette.tone(.caution).opacity(0.18)
        case .accepted: palette.tone(.positive).opacity(0.18)
        }
    }
}

/// One rounded ring that spreads from the tile and fades, again and again.
private struct Halo: View {
    let radius: CGFloat
    let delay: Double
    let on: Bool
    @Environment(\.corePalette) private var palette

    var body: some View {
        LoopPhase(on: on, leg: .easeOut(duration: 3.2), start: .seconds(delay)) { out in
            coreShape(radius).strokeBorder(palette.accent.fill.opacity(0.6), lineWidth: 1.5)
                .scaleEffect(out ? 1.45 : 1).opacity(on ? (out ? 0 : 0.7) : 0)
        }
        .allowsHitTesting(false)
    }
}
