import AinkradUI
import AppKit
import SwiftUI

/// The colours inside every terminal (Settings → Terminals → Theme); the window around it stays glass. The mockup's four
/// palettes (`parts.css`).
enum TerminalTheme: String, CaseIterable, Sendable {
    /// Graphite at night, Paper by day: the terminal follows the window's appearance (the default).
    case automatic, graphite, midnight, ember, paper

    var title: String { self == .automatic ? "Match Appearance" : rawValue.capitalized }

    /// The palette drawn: Automatic picks by the appearance; the others are themselves.
    func resolved(_ scheme: ColorScheme) -> TerminalTheme {
        self == .automatic ? (scheme == .light ? .paper : .graphite) : self
    }
    /// Dark text on a light background: its blur is a light one.
    var isLight: Bool { self == .paper }

    /// Background, text, dim, then green, red, yellow, blue, magenta, cyan, bright white and the cursor.
    var colors: TerminalColors {
        switch self {
        case .automatic, .graphite:
            TerminalColors(
                0x111317, 0xD9DCE2, 0x7D8490, 0x7FDDA4, 0xFF8C82, 0xE9C271, 0x86B9FF, 0xCBA6FF, 0x82D7DF, 0xFFFFFF,
                0xD9DCE2)
        case .midnight:
            TerminalColors(
                0x0B1322, 0xCFDDF2, 0x6B7F9B, 0x79D8B0, 0xFF8F9A, 0xF1C878, 0x7FB2FF, 0xB9A3FF, 0x6FD3E6, 0xFFFFFF,
                0x7FB2FF)
        case .ember:
            TerminalColors(
                0x17120E, 0xEADFD3, 0x8E8072, 0xA9D38E, 0xF2866D, 0xF1C064, 0x90B8E8, 0xD89CD2, 0x88D0C2, 0xFFF7EE,
                0xF1C064)
        case .paper:
            TerminalColors(
                0xF7F6F2, 0x24292F, 0x6E7781, 0x1A7F37, 0xCF222E, 0x9A6700, 0x0550AE, 0x8250DF, 0x1B7C83, 0x000000,
                0x24292F)
        }
    }
}

/// One palette's colours.
struct TerminalColors: Sendable {
    let background, text, dim, green, red, yellow, blue, magenta, cyan, white, cursor: UInt32

    init(
        _ background: UInt32, _ text: UInt32, _ dim: UInt32, _ green: UInt32, _ red: UInt32, _ yellow: UInt32,
        _ blue: UInt32, _ magenta: UInt32, _ cyan: UInt32, _ white: UInt32, _ cursor: UInt32
    ) {
        self.background = background
        self.text = text
        self.dim = dim
        self.green = green
        self.red = red
        self.yellow = yellow
        self.blue = blue
        self.magenta = magenta
        self.cyan = cyan
        self.white = white
        self.cursor = cursor
    }

    /// The 16 ANSI colours: black and bright black are the dim ink, so they still read on the dark wells.
    var ansi: [UInt32] {
        let normal = [dim, red, green, yellow, blue, magenta, cyan, text]
        return normal + [dim, red, green, yellow, blue, magenta, cyan, white]
    }

    static func ns(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static func color(_ hex: UInt32) -> Color { Color(nsColor: ns(hex)) }
}

/// Terminal fonts: MesloLGS NF, bundled (it has the Nerd Font glyphs powerline prompts use), then SF Mono and Menlo,
/// which every Mac has. Nothing is downloaded.
enum TerminalFont: String, CaseIterable, Sendable {
    case meslo, sfMono, menlo

    var title: String {
        switch self {
        case .meslo: "MesloLGS NF"
        case .sfMono: "SF Mono"
        case .menlo: "Menlo"
        }
    }

    @MainActor func font(_ size: CGFloat) -> NSFont {
        let system = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        switch self {
        case .meslo:
            BundledFonts.register()
            return NSFont(name: BundledFonts.meslo, size: size) ?? system
        case .sfMono: return system
        case .menlo: return NSFont(name: "Menlo", size: size) ?? system
        }
    }

    @MainActor func swiftUI(_ size: CGFloat) -> Font {
        switch self {
        case .meslo:
            BundledFonts.register()
            return .custom(BundledFonts.meslo, size: size)
        case .sfMono: return .system(size: size, design: .monospaced)
        case .menlo: return .custom("Menlo", size: size)
        }
    }
}

/// The fonts inside the app (`Resources/Fonts`, licence beside them), registered for this process only, so nothing is
/// installed on the Mac.
@MainActor
enum BundledFonts {
    /// MesloLGS NF Regular's PostScript name; its bold and italic faces come with it.
    static let meslo = "MesloLGS-NF-Regular"
    private static var registered = false

    static func register(from bundle: Bundle = .main) {
        guard !registered else { return }
        registered = true
        for url in bundle.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

/// How the cursor looks where you type.
enum CursorShape: String, CaseIterable, Sendable {
    case block, bar, underline

    var title: String { rawValue.capitalized }
}

/// Everything a terminal draws with, handed to each screen; its defaults are Settings' own.
struct TerminalStyle: Equatable {
    var theme = Prefs.terminalTheme.initial
    var font = Prefs.terminalFont.initial
    var size = Prefs.terminalSize.initial
    var cursor = Prefs.terminalCursor.initial
    /// Blink, unless Reduce Motion is on.
    var blink = Prefs.terminalBlink.initial
    /// The background: the theme's colour, solid or see-through.
    var look = CoreLook(
        mode: Prefs.terminalLook.initial, opacity: Prefs.terminalOpacity.initial, blur: Prefs.terminalBlur.initial)

    var colors: TerminalColors { theme.colors }
    /// The emulator paints its own background only when it is solid; otherwise `TerminalFill` lies behind the text.
    var solid: Bool { look.mode == .solid }
}

/// A terminal's background as its Look (Settings → Terminals → Background), in the theme's colour: every surface's
/// fill, except that Solid is opaque, matching the cells the emulator paints itself.
struct TerminalFill: View {
    let style: TerminalStyle
    var radius = Radius.cardMac

    var body: some View {
        let color = TerminalColors.color(style.colors.background)
        Group {
            if style.solid {
                coreShape(radius).fill(color)
            } else {
                AppSurfaceFill(style.look, radius: radius, tint: color)
            }
        }
        .environment(\.colorScheme, style.theme.isLight ? .light : .dark)
    }
}

/// Settings → Terminals as one `TerminalStyle`, kept current: every screen, row, empty state and preview reads it here,
/// so a change shows everywhere at once. The size is held to Settings' range; Reduce Motion stills the blink, and
/// Reduce Transparency makes the background solid, as on every other surface.
@MainActor @propertyWrapper
struct TerminalStyleSetting: DynamicProperty {
    @AppStorage(Prefs.terminalTheme) private var theme: TerminalTheme
    @AppStorage(Prefs.terminalFont) private var font: TerminalFont
    @AppStorage(Prefs.terminalSize) private var size: Int
    @AppStorage(Prefs.terminalCursor) private var cursor: CursorShape
    @AppStorage(Prefs.terminalBlink) private var blink: Bool
    @AppStorage(Prefs.terminalLook) private var look: SurfaceMode
    @AppStorage(Prefs.terminalOpacity) private var opacity: Double
    @AppStorage(Prefs.terminalBlur) private var blur: Double
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    init() {}

    var wrappedValue: TerminalStyle {
        TerminalStyle(
            theme: theme.resolved(scheme), font: font,
            size: min(max(size, Prefs.terminalSizes.lowerBound), Prefs.terminalSizes.upperBound), cursor: cursor,
            blink: blink && !reduce, look: CoreLook(mode: opaque ? .solid : look, opacity: opacity, blur: blur))
    }
}
