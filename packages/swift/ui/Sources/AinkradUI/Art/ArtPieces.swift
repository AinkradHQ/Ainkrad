import SwiftUI

/// The parts pictures are made of (Setup's step pictures): flat rounded tiles with a glyph, small cards, a terminal, and
/// the calm loops that bring them to life (float, ripple, breathing). Rounded rects only; nothing follows the cursor;
/// Reduce Motion keeps fades.

/// A large rounded tile with a glyph: a thing in a picture (a Mac, a Core, a machine).
public struct CoreArtTile: View {
    let symbol: String
    let size: CGFloat
    let tone: Tone?
    @Environment(\.corePalette) private var palette

    /// `tone` tints it (`.positive` once linked); nil is the plain well.
    public init(_ symbol: String, size: CGFloat = 64, tone: Tone? = nil) {
        self.symbol = symbol
        self.size = size
        self.tone = tone
    }

    public var body: some View {
        Image(systemName: symbol).coreFont(size: size * 0.4)
            .foregroundStyle(tone.map { palette.tone($0) } ?? GlassInk.primary)
            .frame(width: size, height: size)
            .background(tone.map { palette.tone($0).opacity(0.16) } ?? GlassInk.well, in: coreShape(size / 4.2))
            .overlay { coreShape(size / 4.2).strokeBorder(GlassInk.wellEdge.opacity(0.4), lineWidth: 1) }
            .coreAnimation(Motion.out(Motion.move), value: tone)
            .accessibilityHidden(true)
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
        .background(GlassInk.selection, in: coreShape(Radius.control + 2))
        .overlay { coreShape(Radius.control + 2).strokeBorder(GlassInk.wellEdge.opacity(0.4), lineWidth: 1) }
        .accessibilityElement(children: .combine)
    }
}

/// A terminal window in a picture: its lines appear one by one, as if typed.
public struct CoreTerminalArt: View {
    public struct Line: Hashable, Sendable {
        public let text: String
        public let tone: Tone?
        public init(_ text: String, tone: Tone? = nil) {
            self.text = text
            self.tone = tone
        }
    }

    let lines: [Line]
    @Environment(\.corePalette) private var palette
    @State private var shown = 0

    public init(_ lines: [Line]) { self.lines = lines }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: 6) {
                // The window's traffic lights: the one place circles belong.
                ForEach([Color(hex: 0xFF5F57), Color(hex: 0xFEBC2E), Color(hex: 0x28C840)], id: \.self) {
                    Circle().fill($0).frame(width: 9, height: 9)
                }
            }
            .padding(.bottom, Space.s1)
            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                Text(line.text).coreFont(size: MacTextSize.meta, design: .monospaced)
                    .foregroundStyle(line.tone.map { palette.tone($0) } ?? GlassInk.primary)
                    .lineLimit(1).truncationMode(.middle)
                    .opacity(i < shown ? 1 : 0)
            }
        }
        .padding(Space.s4)
        .frame(width: 260, alignment: .leading)
        .background(GlassInk.shade(0.28), in: coreShape(Radius.cardMac))
        .overlay { coreShape(Radius.cardMac).strokeBorder(GlassInk.wellEdge.opacity(0.4), lineWidth: 1) }
        .task(id: lines) {
            shown = 0
            try? await Task.sleep(for: .milliseconds(350))
            for i in lines.indices {
                withAnimation(.easeOut(duration: 0.3)) { shown = i + 1 }
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Floats a few points up and down, slowly, while `on`. Reduce Motion holds it still.
    public func coreFloat(_ on: Bool = true) -> some View { modifier(Float(on: on)) }

    /// Rounded rings that spread from the view and fade, while `on`: something is being looked for or waited on. Reduce
    /// Motion breathes the view instead.
    public func coreRipple(_ on: Bool = true, radius: CGFloat = 15) -> some View {
        modifier(Ripple(on: on, radius: radius))
    }
}

private struct Float: ViewModifier {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var up = false
    func body(content: Content) -> some View {
        content.offset(y: up && on && !reduce ? -5 : 0)
            .onAppear { withAnimation(.easeInOut(duration: 2.5).repeatForever(autoreverses: true)) { up = true } }
    }
}

private struct Ripple: ViewModifier {
    let on: Bool
    let radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var spread = false
    func body(content: Content) -> some View {
        content
            .background {
                if on && !reduce {
                    coreShape(radius).stroke(GlassInk.live, lineWidth: 1.5)
                        .scaleEffect(spread ? 1.8 : 1).opacity(spread ? 0 : 0.55)
                        .onAppear {
                            withAnimation(.easeOut(duration: 2.8).repeatForever(autoreverses: false)) { spread = true }
                        }
                        .onDisappear { spread = false }
                }
            }
            .coreBreathing(on && reduce)
    }
}
