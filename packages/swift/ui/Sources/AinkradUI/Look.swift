import Observation
import SwiftUI

/// What sits inside every glass rim (Ahmed, 2026-11-06): the content background of every pane, card, dialog, pop-up and
/// menu. Settings, Appearance holds the one for the whole app; an app's own settings may replace it for that app.
public struct CoreLook: Equatable, Sendable {
    public var mode: SurfaceMode
    /// 0.05 (almost clear) to 1 (solid).
    public var opacity: Double
    /// 0 (sharp) to 1 (the full frosted glass): how much of the blur shows. Only a Blurred look uses it.
    public var blur: Double
    public init(mode: SurfaceMode, opacity: Double, blur: Double = 1) {
        self.mode = mode
        self.opacity = opacity
        self.blur = blur
    }
    public static let standard = CoreLook(mode: .blurred, opacity: 0.6)
}

extension EnvironmentValues {
    /// The Look in force here: Appearance's, or the app's own where the app replaces it.
    @Entry public var coreLook: CoreLook = .standard
}

/// Settings, Appearance, Content background: the Look every surface uses unless its app replaces it.
@MainActor @Observable
public final class LookPrefs {
    public static let shared = LookPrefs()
    public var mode: SurfaceMode { didSet { save() } }
    public var opacity: Double { didSet { save() } }
    /// The Blur slider of setup: how much frosted glass shows through on a Blurred look.
    public var blur: Double { didSet { save() } }
    private let d = UserDefaults.standard
    private init() {
        mode = SurfaceMode(rawValue: d.string(forKey: "look.mode") ?? "") ?? CoreLook.standard.mode
        opacity = d.object(forKey: "look.opacity") as? Double ?? CoreLook.standard.opacity
        blur = d.object(forKey: "look.blur") as? Double ?? CoreLook.standard.blur
    }
    private func save() {
        d.set(mode.rawValue, forKey: "look.mode")
        d.set(opacity, forKey: "look.opacity")
        d.set(blur, forKey: "look.blur")
    }

    public var look: CoreLook { CoreLook(mode: mode, opacity: opacity, blur: blur) }
}

extension View {
    /// The one outer surface (Ahmed, 2026-11-15: no glass): the content on the Look's background, clipped to the rounded
    /// corner, with a soft shadow for depth. Panes, dialogs, pop-ups and menus; never cards inside content (`coreWell`).
    public func coreFrame(radius: CGFloat = Radius.pane) -> some View {
        modifier(FrameModifier(radius: radius, fill: true))
    }

    /// The frame without its background, for content that draws its own (the terminal screen). Same structure as
    /// `coreFrame`, so switching between the two never rebuilds the content.
    func coreFrame(radius: CGFloat, fill: Bool) -> some View {
        modifier(FrameModifier(radius: radius, fill: fill))
    }
}

struct FrameModifier: ViewModifier {
    let radius: CGFloat
    let fill: Bool
    @Environment(\.coreLook) private var look
    func body(content: Content) -> some View {
        // Every surface follows Appearance (Ahmed, 2026-11-21: the launcher, dialogs, the bell and menus did not).
        content
            .foregroundStyle(GlassInk.primary)
            .background { if fill { AppSurfaceFill(look, radius: radius) } }
            .clipShape(coreShape(radius))
            .shadow(color: GlassInk.shade(0.22), radius: 18, y: 6)
    }
}

/// What a pane's content asks of the pane's background: Appearance's Look, its app's own, or nothing because it draws its
/// own (the terminal screen, which carries its theme's colour).
public enum PaneLook: Equatable, Sendable {
    case inherit
    case look(CoreLook)
    case own
}

public struct PaneLookKey: PreferenceKey {
    public static let defaultValue: PaneLook = .inherit
    public static func reduce(value: inout PaneLook, nextValue: () -> PaneLook) {
        let next = nextValue()
        if next != .inherit { value = next }
    }
}

extension View {
    /// An app's pane content: replace Appearance's Look in this pane (nil keeps it), or `own: true` to draw its own.
    public func paneLook(_ look: CoreLook?, own: Bool = false) -> some View {
        preference(key: PaneLookKey.self, value: own ? .own : look.map(PaneLook.look) ?? .inherit)
    }
}

extension View {
    /// A card or component inside content (Ahmed, 2026-11-06: the glass frame is only for panes, dialogs, pop-ups and
    /// menus, never for what sits inside them): a raised card, one step lighter than the pane with a soft shadow, lit when active.
    public func coreWell(radius: CGFloat = Radius.cardMac, active: Bool = false) -> some View {
        // The shadow comes from the card's shape, not from the whole card: shadowing the content too made the system
        // shade every glyph and redraw it on each scroll frame (Ahmed, 2026-11-16: "all scrolls feel glitchy").
        background {
            CardFill(radius: radius, active: active).shadow(color: GlassInk.shade(0.14), radius: 6, y: 2)
        }
    }
}

/// A card's fill (Ahmed, 2026-11-15): it follows the Content background one step weaker than the pane, so a card never
/// glows solid white on a see-through pane. Its opacity scales with the Look's; Reduce Transparency makes it solid.
struct CardFill: View {
    let radius: CGFloat
    let active: Bool
    @Environment(\.coreLook) private var look
    @Environment(\.coreSolidOnly) private var solid

    var body: some View {
        let shape = coreShape(radius)
        // Night: a light lift over the dark pane. Day: white, as see-through as the Look allows.
        let day = solid ? 0.95 : min(0.92, 0.2 + look.opacity * 0.55) + (active ? 0.08 : 0)
        let night = (solid ? 0.08 : 0.06) + (active ? 0.03 : 0)
        // No blur of its own (Ahmed, 2026-11-16: scrolling stuttered): the pane under it is already blurred by the Look,
        // and a material per card was recomputed for every card on every scroll frame (measured: the session's seven cards
        // alone doubled the dropped frames). The tint still follows the Look's opacity.
        shape.fill(GlassInk.adaptive(.white.opacity(night), day: .white.opacity(day)))
    }
}
