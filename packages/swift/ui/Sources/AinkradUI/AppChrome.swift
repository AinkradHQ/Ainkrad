import SwiftUI

/// The parts every app (Terminals, Agents, …) is built from, so they look the same (Ahmed, 2026-11-05: "unify the look,
/// keep the terminal version"): the surface inside the pane's glass rim, the header's filter and action tiles, and the
/// footer's status chips and key line.

/// The app's background inside the pane, rounded: one Look as a fill.
public struct AppSurfaceFill: View {
    let look: CoreLook
    let radius: CGFloat
    @Environment(\.coreSolidOnly) private var solidOnly
    @Environment(\.corePalette) private var palette
    /// The one tint every surface uses, for every mode (Ahmed, 2026-11-05: the same settings must look the same
    /// everywhere). Neutral since 2026-11-15 (Ahmed: calm, the landing page's tones): near-black at night, light grey by
    /// day, so a white card stands out on a pane.
    private static let tint = GlassInk.adaptive(Color(hex: 0x0E0F11), day: Color(hex: 0xEEEFF2))
    /// The Look (Settings, Appearance) as a fill.
    public init(_ look: CoreLook, radius: CGFloat = Radius.cardMac) {
        self.look = look
        self.radius = radius
    }
    public var body: some View {
        let shape = coreShape(radius)
        ZStack {
            if solidOnly {
                shape.fill(Self.tint)
            } else {
                // Blurred: the tint over frosted glass. Clear: the tint over the sky, sharp. Solid: nearly opaque.
                if look.mode == .blurred { shape.fill(.ultraThinMaterial).opacity(look.blur) }
                if look.mode == .solid {
                    shape.fill(Self.tint.opacity(0.5 + look.opacity * 0.5))
                } else {
                    shape.fill(Self.tint.opacity(look.opacity))
                }
            }
        }
        .environment(\.colorScheme, palette.colorScheme)
        .animation(Motion.out(Motion.ui), value: look)
    }
}

/// A header filter: glass tile with its count and key; the lit one is white glass.
public struct AppFilterTile: View {
    let title: String
    let count: Int
    let on: Bool
    let key: String
    let pick: () -> Void
    public init(title: String, count: Int, on: Bool, key: String, pick: @escaping () -> Void) {
        self.title = title
        self.count = count
        self.on = on
        self.key = key
        self.pick = pick
    }
    public var body: some View {
        Button(action: pick) {
            HStack(spacing: Space.s2) {
                Text(title).coreFont(size: MacTextSize.body, weight: on ? .semibold : .regular)
                if count >= 0 {  // a negative count hides the badge (a page with nothing to count)
                    Text("\(count)").coreFont(size: MacTextSize.meta, weight: .semibold).monospacedDigit()
                        .padding(.horizontal, 6).frame(minHeight: 18)
                        .background(GlassInk.lift(on ? 0.22 : 0.1), in: coreShape(Radius.chip))
                        .contentTransition(.numericText())
                }
            }
            .foregroundStyle(on ? GlassInk.primary : GlassInk.secondary)
            .padding(.horizontal, Space.s3).frame(height: MacSize.controlMd + 4)
        }
        .buttonStyle(
            CoreControlStyle { label, state in
                label
                    .background(
                        on ? GlassInk.lift(0.16) : state.hover ? GlassInk.lift(0.07) : .clear,
                        in: coreShape(Radius.control)
                    )
                    .contentShape(coreShape(Radius.control))
                    .corePress(state.pressed, shade: 0)
            }
        )
        // The key shows in the tooltip, not on the tab (Ahmed, 2026-11-15).
        .help(key.isEmpty ? title : "\(title)  \(key)")
        .animation(Motion.out(Motion.hover), value: on)
        .accessibilityLabel(count >= 0 ? "\(title), \(count)" : title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A header action: an icon that bounces once on hover (or pulses while something waits), a word and its key.
public struct AppActionTile: View {
    let title: String
    let symbol: String
    let key: String
    let hue: Hue
    let prominent: Bool
    let pulse: Bool
    let help: String?
    let run: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.corePalette) private var palette
    /// `help` replaces the tooltip (a disabled tile can say why).
    public init(
        title: String, symbol: String, key: String, hue: Hue, prominent: Bool = false, pulse: Bool = false,
        help: String? = nil, run: @escaping () -> Void
    ) {
        self.help = help
        self.title = title
        self.symbol = symbol
        self.key = key
        self.hue = hue
        self.prominent = prominent
        self.pulse = pulse
        self.run = run
    }
    /// The accent takes the main button's fill and label (graphite is light with a dark label at night); other hues are
    /// a white label on the hue.
    private var fill: Color { hue == .accent ? palette.accent.buttonFill : palette.fill(hue) }
    private var ink: Color { hue == .accent ? palette.accent.buttonInk : .white }
    public var body: some View {
        Button(action: run) {
            HStack(spacing: Space.s2) {
                Image(systemName: symbol).coreFont(size: MacTextSize.body, weight: .semibold)
                    .corePulse(pulse)
                Text(title).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
            }
            .foregroundStyle(prominent || pulse ? ink : GlassInk.primary)
            .padding(.horizontal, Space.s3).frame(height: MacSize.controlMd + 4)
        }
        .buttonStyle(
            CoreControlStyle { label, state in
                label
                    .coreEnterBounce(state.hover)
                    .background(
                        prominent || pulse
                            ? fill.opacity(state.hover ? 0.9 : 1)
                            : state.hover ? GlassInk.wellHover : GlassInk.well,
                        in: coreShape(Radius.control)
                    )
                    .contentShape(coreShape(Radius.control))
                    .corePress(state.pressed, shade: 0)
            }
        )
        // The key runs it; it shows in the tooltip, not on the tile (Ahmed, 2026-11-15).
        .help(help ?? (key.isEmpty ? title : "\(title)  \(key)"))
        .coreDimWhenDisabled(enabled)
        .fixedSize()
    }
}

/// A footer status chip: icon in its colour and a count.
public struct AppStatChip: View {
    let symbol: String
    let text: String
    let hue: Hue
    @Environment(\.corePalette) private var palette
    public init(_ symbol: String, _ text: String, _ hue: Hue) {
        self.symbol = symbol
        self.text = text
        self.hue = hue
    }
    public var body: some View {
        HStack(spacing: Space.s1) {
            Image(systemName: symbol).coreFont(size: 9, weight: .bold).foregroundStyle(palette.fill(hue))
            Text(text).monospacedDigit()
        }
        .coreFont(size: MacTextSize.meta, weight: .medium)
        .padding(.horizontal, Space.s2).frame(height: MacSize.controlSm + 2)
        .background(GlassInk.well, in: coreShape(Radius.chip))
    }
}

/// An app's header: filters at the left and actions at the right on one row when they fit, else the filters on one row
/// and the actions under them, right-aligned. Nothing is squeezed or spills out of the pane.
public struct AppHeader<Filters: View, Actions: View>: View {
    let filters: Filters
    let actions: Actions
    public init(@ViewBuilder filters: () -> Filters, @ViewBuilder actions: () -> Actions) {
        self.filters = filters()
        self.actions = actions()
    }
    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s2) {
                HStack(spacing: Space.s2) { filters }.fixedSize()
                Spacer(minLength: Space.s3)
                HStack(spacing: Space.s2) { actions }.fixedSize()
            }
            VStack(alignment: .leading, spacing: Space.s2) {
                ScrollView(.horizontal) { HStack(spacing: Space.s2) { filters }.fixedSize() }.scrollIndicators(.never)
                HStack(spacing: Space.s2) {
                    Spacer(minLength: 0)
                    actions
                }
            }
        }
        .padding(.horizontal, Space.s4).padding(.top, Space.s2).padding(.bottom, Space.s3)
    }
}

/// The one slider (Ahmed, 2026-11-05: unify): a glass track with a blue fill and a white knob, the two ends named,
/// the value as a percentage at the right. Drag or click anywhere on the track; ← → step by 5 %.
public struct GlassSlider: View {
    @Environment(\.corePalette) private var palette
    @Binding var value: Double
    let range: ClosedRange<Double>
    let low: String
    let high: String
    /// Every value lands on a 5 % step.
    private let step = 0.05
    @State private var dragging = false
    @FocusState private var focused: Bool
    @Environment(\.layoutDirection) private var direction

    public init(value: Binding<Double>, in range: ClosedRange<Double> = 0...1, low: String, high: String) {
        self._value = value
        self.range = range
        self.low = low
        self.high = high
    }

    private var percent: Int { Int((value * 100).rounded()) }

    public var body: some View {
        HStack(spacing: Space.s3) {
            Text(low).foregroundStyle(GlassInk.secondary).lineLimit(1)
            GeometryReader { g in
                let f = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                let x = g.size.width * CGFloat(min(max(f, 0), 1))
                ZStack(alignment: .leading) {
                    coreShape(3).fill(GlassInk.adaptive(.white.opacity(0.14), day: GlassInk.dayInk.opacity(0.12)))
                        .frame(height: 6)
                    coreShape(3).fill(palette.accent.fill).frame(width: max(6, x), height: 6)
                    CoreGlassKnob(width: 18, height: 18, radius: 6, active: dragging)
                        .offset(x: direction == .rightToLeft ? 9 - x : x - 9)
                }
                .frame(maxHeight: .infinity)
                // Dragging follows the pointer with no easing; only the keyboard path glides (move()).
                .transaction { if dragging { $0.animation = nil } }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { d in
                            dragging = true
                            let along = min(max(d.location.x / max(g.size.width, 1), 0), 1)
                            let t = direction == .rightToLeft ? 1 - along : along
                            let raw = range.lowerBound + Double(t) * (range.upperBound - range.lowerBound)
                            let snapped = min(max((raw / step).rounded() * step, range.lowerBound), range.upperBound)
                            if snapped != value { value = snapped }
                        }
                        .onEnded { _ in dragging = false })
            }
            .frame(height: 24)
            Text(high).foregroundStyle(GlassInk.secondary).lineLimit(1)
            Text("\(percent)%").coreFont(size: MacTextSize.body, weight: .semibold).monospacedDigit()
                .contentTransition(.numericText()).frame(width: 46, alignment: .trailing)
        }
        .focusable().focused($focused).focusEffectDisabled()
        .coreSideKeys { move(Double($0)) }
        .accessibilityElement()
        .accessibilityLabel("\(low) to \(high)")
        .accessibilityValue("\(percent) percent")
        .accessibilityAdjustableAction { direction in
            _ = move(direction == .increment ? 1 : -1)
        }
    }

    private func move(_ steps: Double) -> KeyPress.Result {
        let next = ((value / step).rounded() + steps) * step
        withAnimation(Motion.out(Motion.hover)) { value = min(max(next, range.lowerBound), range.upperBound) }
        return .handled
    }
}

/// A surface's look in three choices (Ahmed, 2026-11-05), shown at the section's top right; the slider sits below.
/// Blurred: the colour over frosted glass. Clear: the colour over the sky, sharp. Solid: opaque.
public enum SurfaceMode: String, CaseIterable, Sendable {
    case blurred, clear, solid

}

public struct SurfaceModeTabs: View {
    @Binding var mode: SurfaceMode
    public init(mode: Binding<SurfaceMode>) { self._mode = mode }
    public var body: some View {
        CoreSegmented(
            "Look",
            segments: [
                CoreSegment(SurfaceMode.blurred, "Blurred", symbol: "drop.halffull"),
                CoreSegment(.clear, "Clear", symbol: "square.dashed"),
                CoreSegment(.solid, "Solid", symbol: "square.fill"),
            ], selection: $mode)
    }
}

/// A settings row: icon and name at the left, the choices filling the rest (Terminals and Agents Defaults).
public struct SettingRow<Content: View>: View {
    let title: String
    let symbol: String
    let content: Content
    public init(_ title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }
    public var body: some View {
        HStack(spacing: Space.s3) {
            Label(title, systemImage: symbol).coreFont(size: MacTextSize.body, weight: .semibold)
                .frame(width: 96, alignment: .leading)
            content
        }
    }
}

/// Where something stands on a short way, as steps (e.g. Off → Test keys → Real keys): the steps passed join in the
/// accent, the current one is lit.
public struct StepTrack: View {
    @Environment(\.corePalette) private var palette
    let steps: [String]
    let at: Int
    public init(_ steps: [String], at: Int) {
        self.steps = steps
        self.at = at
    }
    public var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, name in
                if i > 0 {
                    coreShape(1).fill(i <= at ? palette.accent.fill : GlassInk.track).frame(width: 14, height: 2)
                }
                Text(name)
                    .coreFont(size: MacTextSize.meta, weight: i == at ? .semibold : .regular)
                    .foregroundStyle(i == at ? .white : GlassInk.secondary)
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(
                        i == at ? palette.accent.fill.opacity(0.75) : GlassInk.well, in: coreShape(Radius.chip))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(steps.indices.contains(at) ? steps[at] : "Unknown"), step \(at + 1) of \(steps.count)")
    }
}
