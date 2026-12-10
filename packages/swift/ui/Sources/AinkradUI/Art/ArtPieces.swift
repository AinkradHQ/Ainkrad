import SwiftUI

/// The parts pictures are made of (Setup's step pictures): flat rounded wells, tiles with a glyph, small cards, a
/// terminal, and the calm loops that bring them to life (float, ripple, breathing). Rounded rects only; nothing follows
/// the cursor; Reduce Motion keeps fades.

extension View {
    /// The surface of a part of a picture: a plain well with a faint edge.
    public func coreArtWell(radius: CGFloat = Radius.control, fill: Color = GlassInk.well) -> some View {
        background(fill, in: coreShape(radius))
            .overlay { coreShape(radius).strokeBorder(GlassInk.wellEdge.opacity(0.4), lineWidth: 1) }
    }

    /// Floats a few points up and down, slowly, while `on`. Reduce Motion holds it still.
    public func coreFloat(_ on: Bool = true) -> some View {
        LoopPhase(on: on, animation: .easeInOut(duration: 2.5).repeatForever(autoreverses: true)) { up in
            offset(y: up ? -5 : 0)
        }
    }

    /// Rounded rings that spread from the view and fade, while `on`: something is being looked for or waited on. Reduce
    /// Motion breathes the view instead.
    public func coreRipple(_ on: Bool = true, radius: CGFloat = 15) -> some View {
        modifier(Ripple(on: on, radius: radius))
    }
}

private struct Ripple: ViewModifier {
    let on: Bool
    let radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce

    func body(content: Content) -> some View {
        content
            .background {
                LoopPhase(on: on, animation: .easeOut(duration: 2.8).repeatForever(autoreverses: false)) { spread in
                    coreShape(radius).stroke(GlassInk.live, lineWidth: 1.5)
                        .scaleEffect(spread ? 1.8 : 1).opacity(on && !reduce ? (spread ? 0 : 0.55) : 0)
                }
            }
            .coreBreathing(on && reduce)
    }
}

/// A large rounded tile with a glyph: a thing in a picture (a Mac, a Core, a machine). `badge` puts a small check (or
/// any glyph) on its corner, in `tone`'s colour.
public struct CoreArtTile: View {
    let symbol: String
    let size: CGFloat
    let tone: Tone?
    let badge: String?
    @Environment(\.corePalette) private var palette

    /// `tone` tints it (`.positive` once linked); nil is the plain well.
    public init(_ symbol: String, size: CGFloat = 64, tone: Tone? = nil, badge: String? = nil) {
        self.symbol = symbol
        self.size = size
        self.tone = tone
        self.badge = badge
    }

    public var body: some View {
        Image(systemName: symbol).coreFont(size: size * 0.4)
            .foregroundStyle(tone.map { palette.tone($0) } ?? GlassInk.primary)
            .frame(width: size, height: size)
            .coreArtWell(radius: size / 4.2, fill: tone.map { palette.tone($0).opacity(0.16) } ?? GlassInk.well)
            .overlay(alignment: .topTrailing) {
                if let badge {
                    Image(systemName: badge).coreFont(size: size * 0.16, weight: .bold)
                        .foregroundStyle(palette.accent.buttonInk)
                        .frame(width: size * 0.28, height: size * 0.28)
                        .background(palette.tone(tone ?? .positive), in: coreShape(size * 0.08))
                        .offset(x: size * 0.1, y: -size * 0.1)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .coreAnimation(Motion.out(Motion.move), value: tone)
            .coreAnimation(Motion.out(Motion.move), value: badge)
            .accessibilityHidden(true)
    }
}

/// Where a part will go, not there yet: a dashed tile that ripples while it is awaited.
public struct CoreArtSlot: View {
    let size: CGFloat
    public init(size: CGFloat = 64) { self.size = size }

    public var body: some View {
        coreShape(size / 4.2)
            .strokeBorder(GlassInk.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: [5, 6]))
            .frame(width: size, height: size)
            .coreRipple(radius: size / 4.2)
            .accessibilityHidden(true)
    }
}

/// A part of a picture with its name under it (`quiet` greys the name: not there yet).
public struct CoreArtStop<Tile: View>: View {
    let name: String
    let quiet: Bool
    let tile: Tile

    public init(_ name: String, quiet: Bool = false, @ViewBuilder tile: () -> Tile) {
        self.name = name
        self.quiet = quiet
        self.tile = tile()
    }

    public var body: some View {
        VStack(spacing: Space.s2) {
            tile
            Text(name).coreFont(size: MacTextSize.detail, weight: quiet ? .regular : .semibold)
                .foregroundStyle(quiet ? GlassInk.tertiary : GlassInk.secondary)
                .lineLimit(1)
        }
        .frame(width: 140)
    }
}

/// A small card in a picture: a glyph and two lines ("Pairing link", the code).
public struct CoreArtCard: View {
    let symbol: String
    let title: String
    let detail: String
    let tone: Tone
    @Environment(\.corePalette) private var palette

    public init(symbol: String, title: String, detail: String, tone: Tone = .accent) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.tone = tone
    }

    public var body: some View {
        HStack(spacing: Space.s2) {
            Image(systemName: symbol).coreFont(size: MacTextSize.body, weight: .semibold)
                .foregroundStyle(palette.tone(tone))
            VStack(alignment: .leading, spacing: 0) {
                Text(title).coreFont(size: MacTextSize.meta, weight: .semibold)
                Text(detail).coreFont(size: MacTextSize.meta - 1, design: .monospaced).foregroundStyle(
                    GlassInk.tertiary)
            }
        }
        .padding(.horizontal, Space.s3).padding(.vertical, Space.s2)
        .coreArtWell(radius: Radius.control + 2, fill: GlassInk.selection)
        .accessibilityElement(children: .combine)
    }
}
