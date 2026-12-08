import SwiftUI

/// Interaction states a component can be shown in. Real input drives them; the gallery forces them.
public enum CoreInteraction: Sendable, Hashable { case hover, pressed, focused }

/// The two themes: night (dark) and day ("Light" to people).
public enum CoreTheme: String, CaseIterable, Sendable {
    case night, day
    public init(_ scheme: ColorScheme) { self = scheme == .dark ? .night : .day }
    public var colorScheme: ColorScheme { self == .day ? .light : .dark }
}

extension Color {
    /// `0xRRGGBB`, the way the tokens and mockups write a colour.
    init(hex: UInt32) {
        self.init(
            red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Colour roles for the current theme: the generated theme tokens, the accent and Increase Contrast, all of which
/// `coreTheme()` sets. The hand-written night/day inks that follow the drawing appearance live in `GlassInk`.
public struct Palette: Sendable {
    public let theme: CoreTheme
    private let colors: ThemeColors
    /// System Increase Contrast is on: edges and secondary ink go stronger (set by `coreTheme()`).
    public var increased = false
    /// The accent (Settings, Appearance), set by `coreTheme()`.
    public var accent: CoreAccent = .graphite

    public init(_ theme: CoreTheme) {
        self.theme = theme
        colors = theme == .day ? Themes.dayLight : Themes.night
    }
    public static let night = Palette(.night)
    public static let day = Palette(.day)

    public var colorScheme: ColorScheme { theme.colorScheme }
    public var text: Color { colors.text }
    public var text2: Color { increased ? colors.text : colors.text2 }
    /// A copy of this palette with the system Increase Contrast setting applied.
    public func contrast(_ level: ColorSchemeContrast) -> Palette {
        var copy = self
        copy.increased = level == .increased
        return copy
    }
    /// Ink on a selected row (`GlassInk.selection`).
    public var navActiveInk: Color { colors.navActiveInk }
    public var track: Color { colors.track }
    public var warning: Color { colors.warning }
    public var panelStrong: Color { colors.panelGlassStrong }
    /// The pale veil over the day sky wallpaper (night draws none).
    public var skyVeil: Color { colors.skyVeil }

    /// A state's ink. Fills stay the neutral well for every tone (Ahmed, 2026-11-15: no tinted fills); the colour stays
    /// on the word.
    public func tone(_ tone: Tone) -> Color {
        switch tone {
        case .positive: colors.chipRun
        case .accent: accent.ink
        case .caution: colors.chipWarn
        case .critical: colors.chipFail
        case .neutral: colors.chipQueue
        }
    }

    /// A hue as a fill: tiles, bars, the lit choice.
    public func fill(_ hue: Hue) -> Color {
        switch hue {
        case .accent: accent.fill
        case .green: GlassInk.green
        case .amber: GlassInk.amber
        case .red: GlassInk.red
        case .slate: GlassInk.slate
        case .faint: GlassInk.slate.opacity(0.5)
        }
    }

    /// A hue as text and glyphs: red, amber and the accent have inks that pass contrast; slate reads as secondary text.
    public func ink(_ hue: Hue) -> Color {
        switch hue {
        case .accent: accent.ink
        case .amber: GlassInk.amberInk
        case .red: GlassInk.redInk
        case .slate: GlassInk.secondary
        case .green, .faint: fill(hue)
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
        // The app-level settings, the one place that reads the shared instances: injected for every view below.
        let accent = AccentPrefs.shared
        let look = LookPrefs.shared
        let textSize = TextSizePrefs.shared
        var palette = Palette(CoreTheme(scheme)).contrast(contrast)
        palette.accent = accent.accent
        return
            content
            // Every open dropdown is drawn here, above all content (Ahmed, 2026-11-15). First, so the theme below (palette,
            // ink, tint, font) reaches the menus too: attached last, they were drawn in the night palette by day.
            .coreMenuLayer()
            .coreFont(size: MacTextSize.body)
            .environment(\.corePalette, palette)
            .environment(\.coreLook, look.look)
            .environment(\.coreSolidOnly, reduceTransparency)
            .environment(accent)
            .environment(look)
            .environment(textSize)
            .environment(WallpaperPrefs.shared)
            .foregroundStyle(palette.text)
            // System controls (switches, sliders, pickers, glass buttons) follow the accent, never the Mac's accent colour.
            .tint(palette.accent.fill)
            // No focus rings anywhere (Ahmed, 2026-11-05): the system ring and our own both stay off. Keyboard focus
            // still moves; the focused control is the one that answers Space and Return.
            .focusEffectDisabled()
    }
}

extension View {
    /// Apply once near the root: night when the system is dark, day ("Light" to people) otherwise. It injects the
    /// palette, the Look and the app-level settings (`AccentPrefs`, `LookPrefs`, `TextSizePrefs`, `WallpaperPrefs`);
    /// views outside it draw the defaults.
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
    /// Status inks are darker than the mockups' fills so they read 4.5:1 on the pale glass; `GlassInk` uses the same.
    public static let dayLight: ThemeColors = {
        var t = dayMac
        t.text = GlassInk.dayInk
        t.navActiveInk = GlassInk.dayInk
        t.text2 = GlassInk.dayInk.opacity(0.68)
        t.warning = Color(red: 0.64, green: 0.345, blue: 0)
        t.chipWarn = t.warning
        t.track = GlassInk.dayInk.opacity(0.1)
        t.panelGlassStrong = Color(red: 0.97, green: 0.98, blue: 1, opacity: 0.94)
        t.chipRun = Color(red: 0.082, green: 0.502, blue: 0.239)
        t.chipFail = Color(red: 0.784, green: 0.149, blue: 0.11)
        t.chipQueue = Color(red: 0.278, green: 0.333, blue: 0.412)
        // The mockups' pale veil over the sky, so dark ink reads on it (`tf.css` --veil).
        t.skyVeil = Color(hex: 0xE8F1FB).opacity(0.45)
        return t
    }()
}
