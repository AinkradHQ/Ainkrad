import SwiftUI

/// State badge: a small square in the state's colour and the word. Colour is never the only cue.
public struct StateBadge: View {
    let label: String
    let tone: Tone
    @Environment(\.corePalette) private var palette

    public init(_ label: String, tone: Tone) {
        self.label = label
        self.tone = tone
    }

    public init(_ status: some StatusDisplay) { self.init(status.label, tone: status.tone) }

    public var body: some View {
        // A small square in the state's colour and the word (Ahmed, 2026-11-15: no tinted fill): the square carries the
        // colour, the word carries the meaning.
        HStack(spacing: Space.s1 + 2) {
            coreShape(2).fill(palette.tone(tone)).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(label).coreFont(size: MacTextSize.meta, weight: .medium).foregroundStyle(GlassInk.secondary)
        }
        .frame(minHeight: MacSize.chip)
        .fixedSize()
        .layoutPriority(2)  // titles shrink before badges
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("State: \(label)")
    }
}

/// A small count in a rounded rectangle (sidebar, filter tiles, section headers). One height and one radius, everywhere.
/// Nothing shows for 0 unless `showsZero`; above 99 it reads "99+".
public struct CountBadge: View {
    let count: Int
    let tone: Tone
    let showsZero: Bool
    let label: String?
    @Environment(\.corePalette) private var palette

    /// How loud the count is: `accent` for a count, `caution` for "needs you", `neutral` for a number that is only
    /// information; `positive` and `critical` show their tone's ink on the quiet fill. `label` is what VoiceOver says
    /// after the number ("AI sessions need you" -> "3, AI sessions need you").
    public init(_ count: Int, tone: Tone = .accent, showsZero: Bool = false, label: String? = nil) {
        self.count = count
        self.tone = tone
        self.showsZero = showsZero
        self.label = label
    }

    public var body: some View {
        if count > 0 || showsZero {
            Text(count > 99 ? "99+" : "\(count)")
                .coreFont(size: MacTextSize.meta, weight: .semibold)
                .monospacedDigit()
                // A changing count rolls to its new number instead of jumping (a plain fade under Reduce Motion).
                .contentTransition(.numericText())
                .coreAnimation(Motion.out(Motion.ui), value: count)
                .foregroundStyle(ink)
                .padding(.horizontal, Space.s1 + 2)
                .frame(minWidth: MacSize.chip, minHeight: MacSize.chip)
                .background(fill, in: coreShape(Radius.chip))
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label.map { "\(count), \($0)" } ?? "\(count)")
        }
    }

    private var fill: Color {
        switch tone {
        case .accent: palette.accent.fill
        case .caution: GlassInk.amber
        case .neutral, .positive, .critical: GlassInk.dim
        }
    }

    private var ink: Color {
        switch tone {
        case .accent: .white
        case .caution: .black.opacity(0.78)
        case .neutral: palette.text2
        case .positive, .critical: palette.tone(tone)
        }
    }
}

/// A small label chip: one line, never truncated, at least 64 pt wide. In a row it keeps its width while the title beside
/// it shrinks (higher layout priority).
public struct CoreChip: View {
    let text: String
    let symbol: String?
    @Environment(\.corePalette) private var palette
    public init(_ text: String, symbol: String? = nil) {
        self.text = text
        self.symbol = symbol
    }
    public var body: some View {
        HStack(spacing: Space.s1) {
            if let symbol {
                Image(systemName: symbol).coreFont(size: MacTextSize.meta - 1).accessibilityHidden(true)
            }
            Text(text).coreFont(size: MacTextSize.meta, weight: .medium).lineLimit(1)
        }
        .foregroundStyle(palette.text)
        .padding(.horizontal, Space.s2)
        .frame(minWidth: Space.s8 * 2, minHeight: MacSize.chip)
        .background(GlassInk.well, in: coreShape(Radius.chip))
        .fixedSize()
        .layoutPriority(2)
    }
}

/// A glyph in a subject's hue on a flat well. It bounces when `bounce` changes.
public struct IconTile<Trigger: Equatable>: View {
    let symbol: String
    let hue: Hue
    let size: CGFloat
    let bounce: Trigger
    @Environment(\.corePalette) private var palette
    public init(_ symbol: String, hue: Hue, size: CGFloat = 32, bounce: Trigger) {
        self.symbol = symbol
        self.hue = hue
        self.size = size
        self.bounce = bounce
    }
    public var body: some View {
        // Flat (Ahmed, 2026-11-15: less colour, less glow): the glyph in its hue on a quiet well, no gradient, no edge.
        Image(systemName: symbol).coreFont(size: size * 0.46, weight: .semibold).foregroundStyle(palette.ink(hue))
            .coreBounce(bounce)
            .frame(width: size, height: size)
            .background(GlassInk.well, in: coreShape(size > 40 ? Radius.cardMac : Radius.control))
            .accessibilityHidden(true)
    }
}

extension IconTile where Trigger == Int {
    public init(_ symbol: String, hue: Hue, size: CGFloat = 32) { self.init(symbol, hue: hue, size: size, bounce: 0) }
}

/// A state's small square in its colour, for a list row or a line of text; pair it with words, the colour alone never
/// says which. A live state breathes (`breathe`: seconds per breath); a change of `state` pops it once.
public struct StatusDot: View {
    let color: Color
    let size: CGFloat
    let breathe: Double?
    let state: String

    /// The smaller square, as in a header's quiet line or the top bar.
    public static let small: CGFloat = 7

    public init(color: Color, size: CGFloat = Space.s2, breathe: Double? = nil, state: String = "") {
        self.color = color
        self.size = size
        self.breathe = breathe
        self.state = state
    }

    public var body: some View {
        // Breathing is drawn from the clock at a gentle rate: an endless opacity animation redrew the whole window at
        // 120 Hz while anything worked (2026-12-13).
        // A quick breath (the reconnecting dot's 0.9 s) needs more frames than the loop rate to stay smooth.
        TimelineView(
            .animation(minimumInterval: min(Motion.loopFrame, (breathe ?? 1) / 24), paused: breathe == nil)
        ) { time in
            coreShape(2).fill(color).frame(width: size, height: size)
                .opacity(opacity(at: time.date))
        }
        .keyframeAnimator(initialValue: 1.0, trigger: state) { dot, scale in
            dot.scaleEffect(scale)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(1.6, duration: 0.16)
                CubicKeyframe(1, duration: 0.24)
            }
        }
        .accessibilityHidden(true)
    }

    /// Full, down to 0.3 and back once per `breathe` seconds.
    private func opacity(at date: Date) -> Double {
        guard let breathe, breathe > 0 else { return 1 }
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: breathe) / breathe
        return 0.65 + 0.35 * cos(phase * 2 * .pi)
    }
}
