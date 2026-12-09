import SwiftUI

/// A switch drawn as rounded rectangles (track and knob), never a pill or a circle. The knob slides on the UI ease; under
/// Reduce Motion it fades across. Space or a click flips it. On is the accent (a setting, not a status).
public struct CoreSwitch: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var pressing = false
    /// How far the knob has been slid while held, in points.
    @State private var drag: CGFloat = 0

    /// `title` is the word beside the switch and the VoiceOver label; pass "" when the row names it elsewhere.
    public init(_ title: String = "", isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }

    /// What a press does to the bound value.
    func flip() { isOn.toggle() }

    public var body: some View {
        CoreControl(pressed: pressing) { state in
            HStack(spacing: Space.s2) {
                SwitchTrack(size: .regular, isOn: isOn, drag: drag, held: state.pressed, lit: state.hover)
                if !title.isEmpty { Text(title).coreFont(size: MacTextSize.body, weight: .medium) }
            }
            .contentShape(Rectangle())
        }
        // Press, hold and slide, as Apple's switch (Ahmed, 2026-11-15): the knob follows the pointer and lands on the
        // side it is let go on. A press that barely moves, however long, flips it on release.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { d in
                    pressing = true
                    drag = d.translation.width
                }
                .onEnded { d in
                    pressing = false
                    if abs(d.translation.width) < SwitchTrack.slop {
                        flip()
                    } else {
                        let on = SwitchTrack.Size.regular.landsOn(isOn: isOn, drag: drag)
                        if on != isOn { isOn = on }
                    }
                    drag = 0
                },
            isEnabled: enabled
        )
        .focusable(enabled).focusEffectDisabled()
        .onKeyPress(.space) {
            flip()
            return .handled
        }
        .coreDimWhenDisabled(enabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title.isEmpty ? "Switch" : title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { if enabled { flip() } }
    }
}

/// A switch's track and knob, rounded rectangles both (never a pill or a circle): `CoreSwitch` at the regular size,
/// `GlassToggleTile` at the small one. On is the accent (a setting, not a status). The knob slides on the UI ease; a flip
/// turns it to glass for a moment.
struct SwitchTrack: View {
    enum Size {
        case regular, small
        var width: CGFloat { self == .regular ? 36 : 30 }
        var height: CGFloat { self == .regular ? 20 : 18 }
        static let knob: CGFloat = 14
        var pad: CGFloat { (height - Self.knob) / 2 }
        var maxX: CGFloat { width - Self.knob - pad }
        /// Where the knob is drawn: its side, plus the drag while held, kept inside the track.
        func knobX(isOn: Bool, drag: CGFloat) -> CGFloat { min(max((isOn ? maxX : pad) + drag, pad), maxX) }
        /// The side a knob let go at `drag` lands on.
        func landsOn(isOn: Bool, drag: CGFloat) -> Bool { knobX(isOn: isOn, drag: drag) > (pad + maxX) / 2 }
    }
    /// Movement below this is a press, not a slide.
    static let slop: CGFloat = 3

    let size: Size
    let isOn: Bool
    var drag: CGFloat = 0
    /// Pressed or held: the knob is glass while it lasts.
    var held = false
    /// Hovered: the track steps its fill (the regular switch only).
    var lit = false
    @Environment(\.corePalette) private var palette
    @State private var flipping = false
    @State private var flips = 0

    private var sliding: Bool { held && abs(drag) >= Self.slop }

    var body: some View {
        // While sliding, the track already shows the side the knob would land on.
        let on = sliding ? size.landsOn(isOn: isOn, drag: drag) : isOn
        // Off: a faint ink track, a step stronger on hover.
        let off =
            size == .regular
            ? GlassInk.adaptive(.white.opacity(lit ? 0.32 : 0.24), day: GlassInk.dayInk.opacity(lit ? 0.22 : 0.16))
            : GlassInk.adaptive(.white.opacity(0.18), day: GlassInk.dayInk.opacity(0.16))
        coreShape(Radius.chip)
            .fill(on ? palette.accent.fill.opacity(lit ? 0.9 : 1) : off)
            .overlay(alignment: .leading) {
                CoreGlassKnob(width: Size.knob, height: Size.knob, radius: 4, active: held || flipping)
                    .offset(x: size.knobX(isOn: isOn, drag: drag))
                    // The knob follows the pointer with no easing; letting go glides it to its side.
                    .transaction { if sliding { $0.animation = nil } }
            }
            .frame(width: size.width, height: size.height)
            .coreAnimation(Motion.out(Motion.ui), value: isOn)
            .coreAnimation(Motion.out(Motion.ui), value: drag == 0)
            .animation(Motion.out(Motion.hover), value: on)
            .animation(Motion.out(Motion.hover), value: lit)
            // Each change of value turns the knob to glass, then back after a moment; a second flip restarts the moment.
            .onChange(of: isOn) { flips += 1 }
            .task(id: flips) {
                guard flips > 0 else { return }
                flipping = true
                try? await Task.sleep(for: .milliseconds(280))
                if !Task.isCancelled { flipping = false }
            }
            .accessibilityHidden(true)
    }
}

/// The knob of a switch or slider (Ahmed, 2026-11-15): our rounded rectangle with Apple's Liquid Glass response. At rest
/// a solid white knob; while pressed, dragged or flipping it swells into a clear glass lens over the track, then settles.
/// Reduce Motion: it stays the same size and only turns to glass.
struct CoreGlassKnob: View {
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        knob
            .frame(width: width, height: height)
            .scaleEffect(x: active && !reduce ? 1.4 : 1, y: active && !reduce ? 1.25 : 1)
            .animation(reduce ? Motion.out(Motion.hover) : .spring(response: 0.3, dampingFraction: 0.6), value: active)
    }

    @ViewBuilder private var knob: some View {
        let shape = coreShape(radius)
        if #available(macOS 26, iOS 26, *) {
            shape.fill(.white.opacity(active ? 0.1 : 1))
                .glassEffect(active ? .clear : .regular, in: shape)
                .shadow(color: GlassInk.shade(active ? 0.18 : 0.25), radius: active ? 4 : 1, y: 1)
        } else {
            shape.fill(.white.opacity(active ? 0.7 : 1)).shadow(color: GlassInk.shade(0.25), radius: 1, y: 1)
        }
    }

}

/// An on/off setting as a whole tile, filling its width (Ahmed, 2026-11-05): its icon, the title and a line, and a small
/// rounded switch at the right that slides and fills with the accent when on. Hover steps the fill; a press shrinks it a
/// little.
public struct GlassToggleTile: View {
    let title: String
    let sub: String
    let symbol: String
    @Binding var isOn: Bool

    public init(_ title: String, sub: String, symbol: String, isOn: Binding<Bool>) {
        self.title = title
        self.sub = sub
        self.symbol = symbol
        self._isOn = isOn
    }

    public var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: symbol)
                    .coreFont(size: MacTextSize.headline + 2, weight: .semibold)
                    .coreBounce(isOn)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                    Text(sub).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.primary.opacity(0.7))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.s2)
                SwitchTrack(size: .small, isOn: isOn)
            }
            .padding(.horizontal, Space.s3).padding(.vertical, Space.s3)
            .frame(maxWidth: .infinity, minHeight: MacSize.controlMd + 4)
        }
        .buttonStyle(
            CoreControlStyle { label, state in
                label
                    .foregroundStyle(GlassInk.primary.opacity(isOn || state.hover ? 1 : 0.8))
                    // A neutral well: the switch carries "on".
                    .background { coreShape(Radius.control).fill(state.hover ? GlassInk.wellHover : GlassInk.well) }
                    .contentShape(coreShape(Radius.control))
                    .corePress(state.pressed, shade: 0)
            }
        )
        .focusable(false)
        .coreAnimation(Motion.out(Motion.ui), value: isOn)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}
