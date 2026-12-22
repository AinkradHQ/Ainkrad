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

/// A small count in a rounded rectangle (sidebar, filter tiles, section headers). One height and one radius, everywhere,
/// except `compact` on an icon's corner (the top bar's status icons). Nothing shows for 0 unless `showsZero`; above 99
/// it reads "99+".
public struct CountBadge: View {
    let count: Int
    let tone: Tone
    let showsZero: Bool
    let label: String?
    let compact: Bool
    @Environment(\.corePalette) private var palette

    /// How loud the count is: `accent` for a count, `caution` for "needs you", `neutral` for a number that is only
    /// information; `positive` and `critical` show their tone's ink on the quiet fill. `label` is what VoiceOver says
    /// after the number ("AI sessions need you" -> "3, AI sessions need you").
    public init(
        _ count: Int, tone: Tone = .accent, showsZero: Bool = false, label: String? = nil, compact: Bool = false
    ) {
        self.count = count
        self.compact = compact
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
                .padding(.horizontal, compact ? Space.half : Space.s1 + 2)
                .frame(minWidth: compact ? Space.s4 : MacSize.chip, minHeight: compact ? Space.s4 : MacSize.chip)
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
/// it shrinks (higher layout priority). `mark` draws a provider's mark in place of `symbol`; `tone` colours the words on
/// that tone's wash ("In use"); `compact` is the smaller chip of a row's line or a picture ("Ready on 2 machines");
/// `trailing` adds a small symbol after the words (a picker's chevron); `swaps` makes new words swap in place.
public struct CoreChip: View {
    let text: String
    let symbol: String?
    let mark: String?
    let tone: Tone?
    let compact: Bool
    let trailing: String?
    let swaps: Bool
    @Environment(\.corePalette) private var palette
    public init(
        _ text: String, symbol: String? = nil, mark: String? = nil, tone: Tone? = nil, compact: Bool = false,
        trailing: String? = nil, swaps: Bool = false
    ) {
        self.text = text
        self.symbol = symbol
        self.mark = mark
        self.tone = tone
        self.compact = compact
        self.trailing = trailing
        self.swaps = swaps
    }
    public var body: some View {
        let size = compact ? MacTextSize.micro : MacTextSize.meta
        HStack(spacing: Space.s1) {
            if let mark, AgentMark.has(mark) {
                AgentMark(mark).frame(width: size, height: size)
            } else if let symbol {
                Image(systemName: symbol).coreFont(size: size - 1).accessibilityHidden(true)
            }
            Group {
                if swaps { CoreSwapText(text) } else { Text(verbatim: text).lineLimit(1) }
            }
            .coreFont(size: size, weight: compact ? .semibold : .medium)
            if let trailing {
                Image(systemName: trailing).coreFont(size: size - Space.half, weight: .semibold).opacity(0.7)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(tone.map { palette.tone($0) } ?? (compact ? GlassInk.secondary : palette.text))
        .padding(.horizontal, compact ? Space.s1h : Space.s2)
        .frame(minWidth: compact ? nil : Space.s8 * 2, minHeight: MacSize.chip)
        .background(tone.map { palette.tone($0).opacity(0.14) } ?? GlassInk.well, in: coreShape(Radius.chip))
        .fixedSize()
        .layoutPriority(2)
    }
}

/// A glyph on a flat well, in its subject's hue; `.accent` draws in the main ink (Ahmed, 2026-12-22: icons white), the
/// status hues keep their colour. It bounces when `bounce` changes.
public struct IconTile<Trigger: Equatable>: View {
    let symbol: String
    let hue: Hue
    let size: CGFloat
    let bounce: Trigger
    let mark: String?
    @Environment(\.corePalette) private var palette
    /// `mark`: a provider's mark (`AgentMark`) drawn in place of `symbol` when it has one.
    public init(_ symbol: String, hue: Hue, size: CGFloat = 32, mark: String? = nil, bounce: Trigger) {
        self.symbol = symbol
        self.hue = hue
        self.size = size
        self.mark = mark
        self.bounce = bounce
    }
    public var body: some View {
        if let mark, AgentMark.has(mark) {
            CoreMarkTile(mark, size: size)
        } else {
            // Flat (Ahmed, 2026-11-15: less colour, less glow): the glyph on a quiet well, no gradient, no edge. In the main
            // ink, not the accent (Ahmed, 2026-12-22: icons white); the status hues keep their colour.
            Image(systemName: symbol).coreFont(size: size * CoreMarkTile.glyph, weight: .semibold)
                .foregroundStyle(hue == .accent ? GlassInk.primary : palette.ink(hue))
                .coreBounce(bounce)
                .frame(width: size, height: size)
                .background(GlassInk.well, in: coreShape(size > 40 ? Radius.cardMac : Radius.control))
                .accessibilityHidden(true)
        }
    }
}

extension IconTile where Trigger == Int {
    public init(_ symbol: String, hue: Hue, size: CGFloat = 32, mark: String? = nil) {
        self.init(symbol, hue: hue, size: size, mark: mark, bounce: 0)
    }
}

/// A state's small square in its colour, for a list row or a line of text; pair it with words, the colour alone never
/// says which. A live state breathes (`breathe`: seconds per breath); a change of `state` pops it once.
public struct StatusDot: View {
    let color: Color
    let size: CGFloat
    let breathe: Double?
    let state: String
    @Environment(\.coreLoopsPaused) private var paused

    /// The smaller square, as in a header's quiet line or the top bar.
    public static let small: CGFloat = 7

    public init(color: Color, size: CGFloat = Space.s2, breathe: Double? = nil, state: String = "") {
        self.color = color
        self.size = size
        self.breathe = breathe
        self.state = state
    }

    public var body: some View {
        square
            .frame(width: size, height: size)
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

    @ViewBuilder private var square: some View {
        if let breathe, breathe > 0 {
            #if os(macOS)
            // On Core Animation: an endless SwiftUI animation redrew the whole window at 120 Hz (2026-12-13), and one
            // drawn from the clock still re-rendered it 15 to 24 times a second (2026-12-20).
            BreathingDot(color: color, radius: 2, period: breathe)
            #else
            TimelineView(.animation(minimumInterval: min(Motion.loopFrame, breathe / 24), paused: paused)) { time in
                coreShape(2).fill(color).opacity(Self.opacity(at: time.date, breathe: breathe))
            }
            #endif
        } else {
            coreShape(2).fill(color)
        }
    }

    /// Full, down to 0.3 and back once per `breathe` seconds.
    static func opacity(at date: Date, breathe: Double) -> Double {
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: breathe) / breathe
        return 0.65 + 0.35 * cos(phase * 2 * .pi)
    }
}
