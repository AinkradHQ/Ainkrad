import Observation
import SwiftUI

/// One app's Look (E2-5): it follows Settings, Appearance until "Same as Appearance" is switched off, then the app keeps its own
/// theme (Night or Day) and accent. Stored per app in UserDefaults under `applook.<app>.*`.
@MainActor @Observable
public final class AppLookPrefs {
    private static var all: [String: AppLookPrefs] = [:]
    /// The one instance for an app id ("design", "projects", "lore", "leyline"), so Settings and the pane share state.
    public static func shared(_ app: String) -> AppLookPrefs {
        if let p = all[app] { return p }
        let p = AppLookPrefs(app: app)
        all[app] = p
        return p
    }

    /// Own theme: false is Night, true is Day.
    public var day: Bool {
        didSet {
            d.set(day, forKey: key("day"))
        }
    }
    public var accent: CoreAccent {
        didSet {
            d.set(accent.rawValue, forKey: key("accent"))
        }
    }
    /// True while the app uses its own theme and accent instead of Appearance's (the default is false: it follows).
    public var own: Bool {
        didSet {
            d.set(own, forKey: key("own"))
        }
    }
    /// Own surface (E2-6): Blurred, Clear or Solid, how solid it is (0.05 to 1) and how soft the glass is (0 to 1).
    /// They start at Appearance's values. Used while `own` is on.
    public var mode: SurfaceMode {
        didSet {
            d.set(mode.rawValue, forKey: key("mode"))
        }
    }
    public var opacity: Double {
        didSet {
            d.set(opacity, forKey: key("opacity"))
        }
    }
    public var blur: Double {
        didSet {
            d.set(blur, forKey: key("blur"))
        }
    }

    private let app: String
    @ObservationIgnored private let d: UserDefaults
    private func key(_ k: String) -> String { "applook.\(app).\(k)" }

    public init(app: String, defaults: UserDefaults = .standard) {
        self.app = app
        d = defaults
        let p = "applook.\(app)."
        own = defaults.object(forKey: p + "own") as? Bool ?? false
        day = defaults.object(forKey: p + "day") as? Bool ?? false
        accent = CoreAccent(rawValue: defaults.string(forKey: p + "accent") ?? "") ?? .graphite
        mode = SurfaceMode(rawValue: defaults.string(forKey: p + "mode") ?? "") ?? LookPrefs.shared.mode
        opacity = defaults.object(forKey: p + "opacity") as? Double ?? LookPrefs.shared.opacity
        blur = defaults.object(forKey: p + "blur") as? Double ?? LookPrefs.shared.blur
    }

    /// The app's own surface, or nil to follow Settings, Appearance.
    public var look: CoreLook? { own ? CoreLook(mode: mode, opacity: opacity, blur: blur) : nil }

    /// The accent this app shows: its own while "Same as Appearance" is off, else nil (the global accent).
    public var ownAccent: CoreAccent? { own ? accent : nil }

    /// The palette the app forces, or nil to follow Appearance.
    public var palette: Palette? { own ? (day ? .day : .night) : nil }
}

extension View {
    /// Only the app's own theme (when "Same as Appearance" is off), for a pane that keeps the background the shell gives it.
    public func appLookTheme(_ prefs: AppLookPrefs) -> some View {
        modifier(AppLookThemeModifier(prefs: prefs))
    }
}

private struct AppLookThemeModifier: ViewModifier {
    let prefs: AppLookPrefs
    @Environment(\.corePalette) private var inherited
    @Environment(\.coreLook) private var inheritedLook
    func body(content: Content) -> some View {
        // The accent rides on the palette (`btnPrimary`, `primary`) and on `coreAccent` (switches, selections, tints).
        let accent = prefs.ownAccent
        var palette = prefs.palette ?? inherited
        palette.accent = accent
        return themed(content, prefs.palette)
            .environment(\.coreAccent, accent)
            .environment(\.corePalette, palette)
            .environment(\.coreLook, prefs.look ?? inheritedLook)
            .tint(GlassInk.accent(accent))
    }

    @ViewBuilder private func themed(_ content: Content, _ own: Palette?) -> some View {
        if let own {
            content.environment(\.colorScheme, own.isDay ? .light : .dark).foregroundStyle(own.text)
        } else {
            content
        }
    }
}
