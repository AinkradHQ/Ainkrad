import AppKit
import SwiftUI

/// The colours inside every terminal (Settings → Terminals → Theme); the window around it stays glass. The mockup's four
/// palettes (`parts.css`).
enum TerminalTheme: String, CaseIterable, Sendable {
    case graphite, midnight, ember, paper

    var title: String { rawValue.capitalized }

    /// Background, text, dim, then green, red, yellow, blue, magenta, cyan, bright white and the cursor.
    var colors: TerminalColors {
        switch self {
        case .graphite:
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

/// Fonts on every Mac: nothing to download or bundle.
enum TerminalFont: String, CaseIterable, Sendable {
    case sfMono, menlo

    var title: String { self == .sfMono ? "SF Mono" : "Menlo" }

    func font(_ size: CGFloat) -> NSFont {
        switch self {
        case .sfMono: .monospacedSystemFont(ofSize: size, weight: .regular)
        case .menlo: NSFont(name: "Menlo", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        }
    }

    func swiftUI(_ size: CGFloat) -> Font {
        self == .sfMono ? .system(size: size, design: .monospaced) : .custom("Menlo", size: size)
    }
}

/// How the cursor looks where you type.
enum CursorShape: String, CaseIterable, Sendable {
    case block, bar, underline

    var title: String { rawValue.capitalized }
}

/// Everything a terminal draws with, read once from Settings and handed to each screen.
struct TerminalStyle: Equatable {
    var theme = TerminalTheme.graphite
    var font = TerminalFont.sfMono
    var size = 12
    var cursor = CursorShape.block
    /// Blink, unless Reduce Motion is on.
    var blink = true

    var colors: TerminalColors { theme.colors }
}
