import SwiftUI

#if os(macOS)
import AppKit
#endif

/// Interaction states a component can be shown in. Real input drives them; the gallery forces them.
public enum CoreInteraction: Sendable, Hashable { case hover, pressed, focused }

/// Colour roles for the current theme. Night and day come from `Themes`; roles the night block does not define
/// are derived here from the same tokens, exactly as `tokens.css` does (u-dim 8%/14%, glass card = row tint).
public struct Palette: Sendable {
    public let isDay: Bool
    private let theme: ThemeColors
    /// System Increase Contrast is on: edges and secondary ink go stronger (set by `coreTheme()`).
    public var increased = false
    /// The app's own accent (E2-7), or nil for the global one.
    public var accent: CoreAccent?

    public static let night = Palette(isDay: false, theme: Themes.night)
    public static let day = Palette(isDay: true, theme: Themes.dayLight)

    private func pick(_ key: String, fallback: Color) -> Color { theme.roles[key] ?? fallback }

    public var text: Color { theme["text"] }
    public var text2: Color { increased ? theme["text"] : theme["text2"] }
    /// A copy of this palette with the system Increase Contrast setting applied.
    public func contrast(_ level: ColorSchemeContrast) -> Palette {
        var copy = self
        copy.increased = level == .increased
        return copy
    }
    /// The accent as text (Settings, Appearance).
    public var primary: Color { GlassInk.accentInk(accent) }
    public var btnPrimary: Color { GlassInk.accent(accent) }
    /// Selection, hover and dim fills are the launcher's white glass on every screen (Ahmed, 2026-11-05: one style).
    /// Day: the mockups' lit white row with dark ink.
    public var navActive: Color { isDay ? GlassInk.dayInk.opacity(0.08) : .white.opacity(0.18) }
    public var navActiveInk: Color { isDay ? theme["text"] : .white }
    public var rowHover: Color { isDay ? GlassInk.dayInk.opacity(0.05) : .white.opacity(0.1) }
    public var track: Color { theme["track"] }
    public var warning: Color { theme["warning"] }

    /// Neutral glass card tint (rows, banners): never a blue fill on a large surface. A soft white well in both themes,
    /// not a dark slab.
    public var glassCard: Color { isDay ? GlassInk.dayInk.opacity(0.04) : .white.opacity(0.08) }
    public var panelStrong: Color { pick("panelGlassStrong", fallback: theme["mRead"]) }
    public var uDim: Color { isDay ? GlassInk.dayInk.opacity(0.05) : .white.opacity(0.1) }
    public var uDimHover: Color { isDay ? GlassInk.dayInk.opacity(0.08) : .white.opacity(0.16) }

    /// A state's ink. Fills stay the neutral well for every tone (Ahmed, 2026-11-15: no tinted fills); the colour stays
    /// on the word.
    public func tone(_ tone: Tone) -> Color {
        switch tone {
        case .run: theme["chipRun"]
        case .done: GlassInk.accentInk(accent)
        case .fail: theme["chipFail"]
        case .queue: theme["chipQueue"]
        case .warn: pick("chipWarn", fallback: theme["warning"])
        }
    }
}

private struct PaletteKey: EnvironmentKey { static let defaultValue = Palette.night }
private struct ForcedKey: EnvironmentKey { static let defaultValue: CoreInteraction? = nil }

extension EnvironmentValues {
    /// Set by `coreTheme()` from the colour scheme.
    public var corePalette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
    /// Gallery and previews only: pins a component to hover, pressed or focused.
    public var coreForcedInteraction: CoreInteraction? {
        get { self[ForcedKey.self] }
        set { self[ForcedKey.self] = newValue }
    }
}

private struct SolidOnlyKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Reduce Transparency, as `coreTheme()` read it (or forced by the gallery): surfaces go solid.
    public var coreSolidOnly: Bool {
        get { self[SolidOnlyKey.self] }
        set { self[SolidOnlyKey.self] = newValue }
    }
}

private struct CoreThemeModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func body(content: Content) -> some View {
        let palette = (scheme == .dark ? Palette.night : Palette.day).contrast(contrast)
        content
            // Every open dropdown is drawn here, above all content (Ahmed, 2026-11-15). First, so the theme below (palette,
            // ink, tint, font) reaches the menus too: attached last, they were drawn in the night palette by day.
            .coreMenuLayer()
            .environment(\.corePalette, palette)
            .environment(\.coreSolidOnly, reduceTransparency)
            .foregroundStyle(palette.text)
            // System controls (switches, sliders, pickers, glass buttons) follow the app's blue, never the Mac's accent colour.
            .tint(palette.btnPrimary)
            .font(.system(size: MacTextSize.scaled(MacTextSize.body, by: TextSizePrefs.shared.scale)))
            // No focus rings anywhere (Ahmed, 2026-11-05): the system ring and our own both stay off. Keyboard focus
            // still moves; the focused control is the one that answers Space and Return.
            .focusEffectDisabled()
    }
}

extension View {
    /// Apply once near the root: night when the system is dark, day ("Light" to people) otherwise.
    public func coreTheme() -> some View { modifier(CoreThemeModifier()) }

    /// Motion with the Reduce Motion fallback: the animation becomes a 180 ms fade, never nil (motion spec). Movement the
    /// caller draws is dropped with `coreMove`.
    public func coreAnimation<V: Equatable>(_ animation: Animation, value: V) -> some View {
        modifier(CoreAnimationModifier(animation: animation, value: value))
    }

    /// The disabled look every control shares.
    public func coreDimWhenDisabled(_ enabled: Bool) -> some View { modifier(DimWhenDisabled(enabled: enabled)) }

    /// Keyboard focus without a ring (Ahmed, 2026-11-05; D6): the lifted fill and a 1 pt lift.
    /// Reduce Motion: no lift. One implementation, so every control that calls it answers focus the same way.
    public func coreFocusRing(_ show: Bool, radius: CGFloat) -> some View {
        modifier(CoreFocusLook(show: show, radius: radius))
    }
}

/// Whether a button-styled control should look focused. In a ButtonStyle, `isFocused` reports the nearest focusable
/// *ancestor*, so a click that focused a card or pane lit every button inside it (Ahmed, 2026-11-16, twice). The focus
/// look shows only while the keyboard is navigating: Tab or an arrow turns it on, any click turns it off at once.
public enum CoreKeyboardFocus {
    @MainActor public static func own(_ isFocused: Bool) -> Bool {
        isFocused && CoreInputMode.shared.navigating
    }
}

/// How the person is moving around right now: with the keyboard (Tab, arrows) or the pointer. Observed, so focus looks
/// redraw the moment it changes.
@MainActor @Observable
public final class CoreInputMode {
    public static let shared: CoreInputMode = {
        let m = CoreInputMode()
        m.start()
        return m
    }()
    public private(set) var navigating = false
    @ObservationIgnored private var monitor: Any?

    private func start() {
        #if os(macOS)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { e in
            MainActor.assumeIsolated {
                let keyboard = e.type == .keyDown && Self.navigationKeys.contains(e.keyCode)
                let pointer = e.type != .keyDown
                let now = keyboard ? true : pointer ? false : CoreInputMode.shared.navigating
                if now != CoreInputMode.shared.navigating { CoreInputMode.shared.navigating = now }
            }
            return e
        }
        #endif
    }

    /// Tab, Space and the four arrows: the keys that move or use keyboard focus.
    static let navigationKeys: Set<UInt16> = [48, 49, 123, 124, 125, 126]
}

/// Disabled dims the control to half, not its helper text.
private struct DimWhenDisabled: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View { content.opacity(enabled ? 1 : 0.5) }
}

private struct CoreFocusLook: ViewModifier {
    let show: Bool
    let radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content
            .overlay {
                coreShape(radius).fill(.white.opacity(show ? 0.14 : 0)).allowsHitTesting(false)
            }
            .offset(y: show && !reduce ? -1 : 0)
            .animation(Motion.out(Motion.hover), value: show)
    }
}

extension Motion {
    /// Shared modal entrance (opacity + 0.97 scale on the UI ease) and its 150 ms exit.
    public static func modal(_ shown: Bool, _ reduce: Bool) -> Animation {
        calm(shown ? out(ui) : exit(0.15), reduce)
    }
    /// Reduce Motion keeps a fade: the 180 ms hover ease replaces `animation`, so a change is never an instant cut.
    public static func calm(_ animation: Animation, _ reduce: Bool) -> Animation {
        reduce ? out(hover) : animation
    }
}

private struct CoreAnimationModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let animation: Animation
    let value: V
    func body(content: Content) -> some View {
        content.animation(Motion.calm(animation, reduce), value: value)
    }
}

/// Reduce Motion: translate and scale are dropped (opacity stays). One place so every component agrees.
public func coreMove(_ reduce: Bool, _ distance: CGFloat) -> CGFloat { reduce ? 0 : distance }

/// A rounded rectangle at a token radius. The only shape the system draws.
public func coreShape(_ radius: CGFloat) -> RoundedRectangle {
    RoundedRectangle(cornerRadius: radius, style: .continuous)
}

extension View {
    /// The shape the keyboard focus effect draws, on the Mac; iOS has no focus effect.
    func coreFocusShape(_ radius: CGFloat) -> some View {
        #if os(macOS)
        contentShape(.focusEffect, coreShape(radius))
        #else
        self
        #endif
    }
}

extension Themes {
    /// Day for the Mac: light Liquid Glass with dark ink (Ahmed, 2026-11-12, the approved day mockups: `tf.css`
    /// [data-theme=day] and `ds.css` light). Hand-written over the generated deep-blue `dayMac`, which it replaces.
    /// Status inks are darker than the mockups' fills so they read 4.5:1 on the pale glass.
    public static let dayLight = ThemeColors(
        dayMac.roles.merging(
            [
                "text": GlassInk.dayInk,
                "text2": GlassInk.dayInk.opacity(0.68),
                "warning": Color(red: 0.64, green: 0.345, blue: 0),
                "track": GlassInk.dayInk.opacity(0.1),
                "panelGlassStrong": Color(red: 0.97, green: 0.98, blue: 1, opacity: 0.94),
                "chipRun": Color(red: 0.082, green: 0.502, blue: 0.239),
                "chipFail": Color(red: 0.784, green: 0.149, blue: 0.11),
                "chipQueue": Color(red: 0.278, green: 0.333, blue: 0.412),
                "chipWarn": Color(red: 0.64, green: 0.345, blue: 0),
            ], uniquingKeysWith: { _, new in new }))
}
