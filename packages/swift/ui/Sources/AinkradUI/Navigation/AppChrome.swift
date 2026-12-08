import SwiftUI

// The header and footer parts every app (Terminals, Agents, …) is built from, so they look the same (Ahmed,
// 2026-11-05: "unify the look, keep the terminal version").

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
                    Text("\(count)", bundle: .module).coreFont(size: MacTextSize.meta, weight: .semibold)
                        .monospacedDigit()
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
