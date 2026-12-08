import SwiftUI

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
