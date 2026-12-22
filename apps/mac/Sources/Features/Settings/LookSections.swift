import AinkradUI
import SwiftUI

/// A Look's sliders: how see-through, and on a Blurred look how soft. Content background, Window background and an app's
/// own background share them.
struct LookSliders: View {
    let mode: SurfaceMode
    @Binding var opacity: Double
    @Binding var blur: Double

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            GlassSlider(value: $opacity, in: 0.05...1, low: "See-through", high: "Solid")
            if mode == .blurred { GlassSlider(value: $blur, in: 0...1, low: "Sharp", high: "Soft") }
        }
    }
}

/// Appearance → Look → Window background: behind every app's content on the strip (Ahmed, 2026-12-22).
struct WindowBackgroundSection: View {
    let index: Int
    @Environment(WindowLookPrefs.self) private var prefs

    var body: some View {
        @Bindable var prefs = prefs
        GlassSection(
            "Window background", sub: "Behind every app, so its header and buttons read over the wallpaper.",
            symbol: "macwindow", hue: .accent, index: index
        ) {
            SurfaceModeTabs(mode: $prefs.look.mode)
        } content: {
            LookSliders(mode: prefs.look.mode, opacity: $prefs.look.opacity, blur: $prefs.look.blur)
        }
    }
}

/// An app's own window background, on its settings page: off follows Appearance; on, the app keeps a look of its own.
struct AppWindowBackgroundSection: View {
    let app: Route
    let index: Int
    @Environment(WindowLookPrefs.self) private var prefs

    var body: some View {
        let own = Binding(
            get: { prefs.custom[app.rawValue] != nil },
            set: { prefs.setCustom($0 ? prefs.look : nil, for: app.rawValue) })
        let look = Binding(
            get: { prefs.look(for: app.rawValue) }, set: { prefs.setCustom($0, for: app.rawValue) })
        GlassSection(
            "Window background",
            sub: own.wrappedValue
                ? "\(app.title) has its own."
                : "As Appearance → Window background. Turn on to give \(app.title) its own.",
            symbol: "macwindow", hue: .accent, index: index
        ) {
            CoreSwitch(isOn: own).accessibilityLabel("Own window background")
        } content: {
            if own.wrappedValue {
                VStack(alignment: .leading, spacing: Space.s3) {
                    SurfaceModeTabs(mode: look.mode)
                    LookSliders(mode: look.wrappedValue.mode, opacity: look.opacity, blur: look.blur)
                }
                .transition(.opacity)
            }
        }
        .coreAnimation(Motion.out(Motion.ui), value: own.wrappedValue)
    }
}

/// An app's settings page with its window background last.
struct AppSettingsPage<Content: View>: View {
    let app: Route
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: Space.s4) {
            content
            // After every page's own sections (none has more than five), in the entrance order too.
            AppWindowBackgroundSection(app: app, index: 6).settingsCard("windowBackground")
        }
    }
}
