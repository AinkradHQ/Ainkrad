import Observation
import SwiftUI

/// What sits inside every glass rim (Ahmed, 2026-11-06): the content background of every pane, card, dialog, pop-up and
/// menu. Settings, Appearance holds it for the whole app (`LookPrefs`).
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

/// A surface's look in three choices (Ahmed, 2026-11-05), shown at the section's top right; the slider sits below.
/// Blurred: the colour over frosted glass. Clear: the colour over the sky, sharp. Solid: opaque.
public enum SurfaceMode: String, CaseIterable, Sendable {
    case blurred, clear, solid
}

extension EnvironmentValues {
    /// The Look in force here, set by `coreTheme()` from `LookPrefs`.
    @Entry public var coreLook: CoreLook = .standard
}

/// Settings, Appearance, Content background: the Look every surface uses.
@MainActor @Observable
public final class LookPrefs {
    public static let shared = LookPrefs()
    public var mode: SurfaceMode { didSet { store.set(mode, "look.mode") } }
    public var opacity: Double { didSet { store.set(opacity, "look.opacity") } }
    /// The Blur slider of setup: how much frosted glass shows through on a Blurred look.
    public var blur: Double { didSet { store.set(blur, "look.blur") } }
    @ObservationIgnored private let store: PrefsStore

    init(defaults: UserDefaults = .standard) {
        store = PrefsStore(defaults)
        mode = store.get("look.mode", or: CoreLook.standard.mode)
        opacity = store.get("look.opacity", or: CoreLook.standard.opacity)
        blur = store.get("look.blur", or: CoreLook.standard.blur)
    }

    public var look: CoreLook { CoreLook(mode: mode, opacity: opacity, blur: blur) }
}

/// Settings, Appearance, Window background (Ahmed, 2026-12-22): what sits behind each app's content on the strip, so
/// headers and controls read over any wallpaper. One look for every app; an app can have its own (its settings page).
@MainActor @Observable
public final class WindowLookPrefs {
    public static let shared = WindowLookPrefs()
    public static let standard = CoreLook(mode: .blurred, opacity: 0.35)
    /// Every app's background, unless it has its own.
    public var look: CoreLook { didSet { store(look, prefix: "window.look") } }
    /// The apps with a background of their own, by app id.
    public private(set) var custom: [String: CoreLook]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        look = Self.load(defaults, prefix: "window.look") ?? Self.standard
        let apps = defaults.stringArray(forKey: "window.look.apps") ?? []
        custom = Dictionary(
            uniqueKeysWithValues: apps.compactMap { app in
                Self.load(defaults, prefix: "window.look.\(app)").map { (app, $0) }
            })
    }

    /// The background `app` shows: its own, or every app's.
    public func look(for app: String) -> CoreLook { custom[app] ?? look }

    /// Gives `app` a background of its own, or (nil) back to every app's.
    public func setCustom(_ look: CoreLook?, for app: String) {
        custom[app] = look
        defaults.set(custom.keys.sorted(), forKey: "window.look.apps")
        if let look {
            store(look, prefix: "window.look.\(app)")
        } else {
            for key in ["mode", "opacity", "blur"] { defaults.removeObject(forKey: "window.look.\(app).\(key)") }
        }
    }

    private func store(_ look: CoreLook, prefix: String) {
        defaults.set(look.mode.rawValue, forKey: "\(prefix).mode")
        defaults.set(look.opacity, forKey: "\(prefix).opacity")
        defaults.set(look.blur, forKey: "\(prefix).blur")
    }

    private static func load(_ defaults: UserDefaults, prefix: String) -> CoreLook? {
        guard let mode = defaults.string(forKey: "\(prefix).mode").flatMap(SurfaceMode.init(rawValue:)) else {
            return nil
        }
        return CoreLook(
            mode: mode, opacity: defaults.object(forKey: "\(prefix).opacity") as? Double ?? standard.opacity,
            blur: defaults.object(forKey: "\(prefix).blur") as? Double ?? standard.blur)
    }
}

extension View {
    /// The one outer surface (Ahmed, 2026-11-15: no glass): the content on the Look's background, clipped to the rounded
    /// corner, with a soft shadow for depth. Panes, dialogs, pop-ups and menus; never cards inside content (`coreWell`).
    public func coreFrame(radius: CGFloat = Radius.pane) -> some View {
        modifier(FrameModifier(radius: radius, fill: true))
    }

    /// An outer surface that sits straight on the wallpaper with others beside it (Ahmed, 2026-12-12, the Projects
    /// mockup's `.glass`): the frame plus a thin light rim that sets it off from the wallpaper and its neighbours.
    public func coreIsland(radius: CGFloat = Radius.pane) -> some View {
        modifier(FrameModifier(radius: radius, fill: true)).coreRim(radius)
    }

    /// The island's thin light rim on its own, for a surface that builds its frame another way (a pane).
    func coreRim(_ radius: CGFloat, shown: Bool = true) -> some View {
        overlay {
            coreShape(radius)
                .strokeBorder(GlassInk.adaptive(.white.opacity(0.12), day: .white.opacity(0.75)), lineWidth: 1)
                .opacity(shown ? 1 : 0)
                .allowsHitTesting(false)
        }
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

/// The app's background inside the pane, rounded: one Look as a fill.
public struct AppSurfaceFill: View {
    let look: CoreLook
    let radius: CGFloat
    let tint: Color
    @Environment(\.coreSolidOnly) private var solidOnly
    @Environment(\.corePalette) private var palette
    /// The one tint every surface uses, for every mode (Ahmed, 2026-11-05: the same settings must look the same
    /// everywhere). Neutral since 2026-11-15 (Ahmed: calm, the landing page's tones): near-black at night, light grey by
    /// day, so a white card stands out on a pane.
    public static let surfaceTint = GlassInk.adaptive(Color(hex: 0x0E0F11), day: Color(hex: 0xEEEFF2))
    /// The Look (Settings, Appearance) as a fill, in the surfaces' tint or another (a terminal's background).
    public init(_ look: CoreLook, radius: CGFloat = Radius.cardMac, tint: Color = surfaceTint) {
        self.look = look
        self.radius = radius
        self.tint = tint
    }
    public var body: some View {
        let shape = coreShape(radius)
        ZStack {
            if solidOnly {
                shape.fill(tint)
            } else {
                // Blurred: the tint over frosted glass. Clear: the tint over the sky, sharp. Solid: nearly opaque.
                if look.mode == .blurred { shape.fill(.ultraThinMaterial).opacity(look.blur) }
                if look.mode == .solid {
                    shape.fill(tint.opacity(0.5 + look.opacity * 0.5))
                } else {
                    shape.fill(tint.opacity(look.opacity))
                }
            }
        }
        .environment(\.colorScheme, palette.colorScheme)
        .animation(Motion.out(Motion.ui), value: look)
    }
}

public struct SurfaceModeTabs: View {
    @Binding var mode: SurfaceMode
    public init(mode: Binding<SurfaceMode>) { self._mode = mode }
    public var body: some View {
        CoreSegmented(
            "Look",
            segments: [
                CoreSegment(SurfaceMode.blurred, "Blurred", symbol: "drop.halffull"),
                CoreSegment(.clear, "Clear", symbol: "square.dashed"),
                CoreSegment(.solid, "Solid", symbol: "square.fill"),
            ], selection: $mode)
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
