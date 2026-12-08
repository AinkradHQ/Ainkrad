import Observation
import SwiftUI

/// The app's accent (Ahmed, 2026-11-15): Settings, Appearance. Graphite by default. It colours selection, the main button,
/// switches and icon tiles; the status hues (green, amber, red) never follow it. Views read it from `Palette.accent`.
public enum CoreAccent: String, CaseIterable, Sendable {
    case graphite, violet, blue, teal, copper
    case sky, indigo, green, mint, rose, pink, orange, red

    public var title: String { rawValue.capitalized }
    /// Fills: tiles, switches, selection. White text reads on every one.
    public var fill: Color { Self.fills[self] ?? .gray }
    /// The same hue as text and small glyphs: lighter at night, darker by day.
    public var ink: Color { Self.inks[self] ?? .gray }

    /// The main button's fill and label. Graphite at night is a light fill with a dark label: the mid-grey fill with white
    /// text read as disabled next to the secondary wells. Every other accent keeps its fill and a white label.
    public var buttonFill: Color { self == .graphite ? Self.graphiteButtonFill : fill }
    public var buttonInk: Color { self == .graphite ? Self.graphiteButtonInk : .white }

    /// (night ink, night fill, day ink, day fill).
    private var hex: (UInt32, UInt32, UInt32, UInt32) {
        switch self {
        case .graphite: (0xD6D9DF, 0x555A64, 0x23272E, 0x2B2F36)
        case .violet: (0xADA3F2, 0x6455C9, 0x4A3BBE, 0x5546C8)
        case .blue: (0x85C2FF, 0x4099FF, 0x1A5CC6, 0x1F6BE0)
        case .teal: (0x6CC9B9, 0x1E8475, 0x0E6F61, 0x0F7A6B)
        case .copper: (0xE2A57E, 0xA8633E, 0x9A522A, 0xA65A2E)
        case .sky: (0x8ED3F5, 0x1676AD, 0x0A5F96, 0x0F6FA8)
        case .indigo: (0xA5B1FF, 0x4A56D8, 0x3340B8, 0x3D4AC4)
        case .green: (0x7FD48B, 0x2A8038, 0x1B6A2B, 0x237A33)
        case .mint: (0x7BE0C4, 0x13836B, 0x0A6A55, 0x0E7660)
        case .rose: (0xF5A3B8, 0xC23A63, 0xA82A52, 0xB5325C)
        case .pink: (0xF5A0D8, 0xBE3A96, 0xA02A7C, 0xAE3288)
        case .orange: (0xFFB070, 0xB4520F, 0xA24705, 0xB04F0A)
        case .red: (0xFF9A92, 0xC83A33, 0xB02620, 0xBE2D27)
        }
    }
    // Built once: an adaptive colour is a new dynamic NSColor per call.
    private static let fills = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0, GlassInk.adaptive(Color(hex: $0.hex.1), day: Color(hex: $0.hex.3))) })
    private static let inks = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0, GlassInk.adaptive(Color(hex: $0.hex.0), day: Color(hex: $0.hex.2))) })
    private static let graphiteButtonFill = GlassInk.adaptive(
        Color(red: 0.90, green: 0.91, blue: 0.93), day: CoreAccent.graphite.fill)
    private static let graphiteButtonInk = GlassInk.adaptive(Color(red: 0.09, green: 0.10, blue: 0.12), day: .white)
}

/// The chosen accent, Settings, Appearance. `coreTheme()` puts it on the palette.
@MainActor @Observable
public final class AccentPrefs {
    public static let shared = AccentPrefs()
    public var accent: CoreAccent { didSet { store.set(accent, "look.accent") } }
    @ObservationIgnored private let store: PrefsStore

    init(defaults: UserDefaults = .standard) {
        store = PrefsStore(defaults)
        accent = store.get("look.accent", or: .graphite)
    }
}
