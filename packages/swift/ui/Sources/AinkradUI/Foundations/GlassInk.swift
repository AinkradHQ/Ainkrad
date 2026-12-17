import SwiftUI

/// A subject's or a state's colour family, resolved by `Palette.fill(_:)` and `Palette.ink(_:)`. The accent carries identity,
/// selection and every tile. `amber` is the single "needs you" state (attention, approval, warning). `green`
/// and `red` mean ok and error, only ever on a status, never as a theme or a tint for a subject. `slate` is quiet;
/// `faint` is an unlit tile.
public enum Hue: Sendable, Hashable, CaseIterable {
    case accent, green, amber, red, slate, faint
}

/// The hand-written glass inks (Ahmed, 2026-11-05: glassy, visual, animated, readable, consistent): white ink, soft
/// white wells, vivid status colours. Each is one night and one day colour picked by the appearance it is drawn in;
/// the generated theme roles, the accent and Increase Contrast are `Palette`'s.
public enum GlassInk {
    // Night is the deep-blue glass with white ink; day is light glass with dark ink (Ahmed, 2026-11-12: the approved
    // day mockups, `tf.css` [data-theme=day]). Every token resolves against the appearance it is drawn in, so a subtree
    // forced dark (the terminal) keeps the night values.
    public static let primary = adaptive(.white, day: dayInk)
    public static let secondary = adaptive(.white.opacity(0.72), day: dayInk.opacity(0.68))
    /// The third text level: a detail line, an empty state, a row's name beside its value.
    public static let tertiary = adaptive(.white.opacity(0.5), day: dayInk.opacity(0.5))
    /// Something is running: the calm blue of a live AI Session (Dawn Blue at night).
    public static let live = adaptive(Color(hex: 0x8EC5FF), day: Color(hex: 0x2F6FD6))
    public static let track = adaptive(.white.opacity(0.24), day: dayInk.opacity(0.14))
    // Day wells are a faint ink tint, darker than the pane: white on a near-white pane could not be seen (Ahmed,
    // 2026-11-15). Night keeps its light wells.
    public static let well = adaptive(.white.opacity(0.08), day: dayInk.opacity(0.045))
    public static let wellHover = adaptive(.white.opacity(0.13), day: dayInk.opacity(0.075))
    /// Neutral edge: white 0.30 at night, the least that reads 3:1 over the glass (measured 2026-11-09).
    public static let wellEdge = adaptive(.white.opacity(0.3), day: dayInk.opacity(0.12))
    /// A destructive control's hover: a faint red wash under red ink.
    public static let redWash = red.opacity(0.14)
    // Selection, hover and dim fills are the launcher's white glass on every screen (Ahmed, 2026-11-05: one style). Day:
    // the mockups' lit white row with dark ink.
    /// A selected row or tab (ink: `Palette.navActiveInk`).
    public static let selection = adaptive(.white.opacity(0.18), day: dayInk.opacity(0.08))
    /// A quiet fill: keycaps, counts, a hovered row.
    public static let dim = adaptive(.white.opacity(0.1), day: dayInk.opacity(0.05))
    public static let dimHover = adaptive(.white.opacity(0.16), day: dayInk.opacity(0.08))
    /// Neutral card tint (rows, banners): never an accent fill on a large surface, never a dark slab.
    /// The stage a picture sits on inside a panel (`CoreTwoPaneCard`): a step darker than the glass, plain.
    public static let stage = adaptive(.black.opacity(0.18), day: dayInk.opacity(0.04))
    public static let card = adaptive(.white.opacity(0.08), day: dayInk.opacity(0.04))

    public static let slate = Color(red: 0.55, green: 0.6, blue: 0.7)
    /// Needs you: the one warm hue. Attention, approval waiting, a warning. Never decoration.
    public static let amber = Color(red: 1, green: 0.62, blue: 0.1)
    /// Status only: ok. Muted use, on a state badge, meter or dot. Darker by day so it reads as text on light glass.
    public static let green = adaptive(
        Color(red: 0.2, green: 0.85, blue: 0.45), day: Color(red: 0.09, green: 0.5, blue: 0.23))
    /// Status only: error or a destructive action.
    public static let red = adaptive(
        Color(red: 1, green: 0.38, blue: 0.4), day: Color(red: 0.9, green: 0.2, blue: 0.165))
    // The same hues as TEXT: lighter at night, darker by day (the day theme's status inks), so red and amber read 4.5:1
    // or better on the glass. Fills, tiles and bars keep the hues above.
    public static let amberInk = adaptive(Color(red: 1, green: 0.70, blue: 0.30), day: Themes.dayLight.warning)
    public static let redInk = adaptive(Color(red: 1, green: 0.64, blue: 0.62), day: Themes.dayLight.chipFail)

    /// Day ink: `#0F172A`.
    static let dayInk = Color(hex: 0x0F172A)

    /// A lift on the glass (selection, hover, keycaps, counts): white `o` at night; by day the stronger white that reads
    /// over pale glass (the mockups' wells are 0.55 to 0.75); zero stays zero.
    public static func lift(_ o: Double) -> Color {
        adaptive(.white.opacity(o), day: dayInk.opacity(min(0.12, o * 0.6)))
    }
    /// A drop shadow: black `o` at night; by day a soft blue shade at half the weight (`ds.css` --shade).
    public static func shade(_ o: Double) -> Color {
        adaptive(.black.opacity(o), day: .black.opacity(o * 0.5))
    }

    /// One colour for night and one for day, picked by the appearance the view is drawn in (NSApp holds Day/Night).
    public static func adaptive(_ night: Color, day: Color) -> Color {
        #if canImport(AppKit)
        let n = NSColor(night)
        let d = NSColor(day)
        return Color(
            nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? n : d })
        #else
        let n = UIColor(night)
        let d = UIColor(day)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? n : d })
        #endif
    }
}

/// How far something steps back, as an opacity: an offline machine's faded words, a strip that must still read, output
/// under a cover (reconnecting, offline), and output behind (an ended terminal's, a split's other pane).
public enum Fade {
    public static let faded = 0.5
    public static let muted = 0.8
    public static let covered = 0.3
    public static let behind = 0.62
}

/// The one separator the house allows: `CoreSplitButton`'s line between its two sides (Ahmed's design, 2026-12-16).
enum Hairline {
    static let width: CGFloat = 1
    /// In the button's own ink.
    static let opacity = 0.3
}
