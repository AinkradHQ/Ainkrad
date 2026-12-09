import AinkradUI
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Night, day, or whatever the Mac uses. Applied to the whole app (`NSApp.appearance`).
enum AppTheme: String, CaseIterable, Sendable {
    case system, night, day
    static let key = "mac.theme"

    @MainActor func apply() {
        NSApp.appearance =
            switch self {
            case .system: nil
            case .night: NSAppearance(named: .darkAqua)
            case .day: NSAppearance(named: .aqua)
            }
    }
}

/// Settings (⌘,): General, Appearance, Advanced. Its own window with a hidden title bar, so our tabs (AinkradUI
/// `CoreTabs`) sit in the unified title bar beside the traffic lights: the app accent, no toolbar, no separator line.
struct SettingsView: View {
    static let windowID = "settings"
    @AppStorage("settings.page") private var page = SettingsPage.general

    var body: some View {
        VStack(spacing: 0) {
            CoreTabs("Settings", tabs: SettingsPage.allCases.map { CoreTab($0, $0.title) }, selection: $page)
                .padding(.top, Space.s1)
                .frame(maxWidth: .infinity)
            Group {
                switch page {
                case .general: GeneralPage()
                case .appearance: AppearancePage()
                case .advanced: AdvancedPage()
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .ignoresSafeArea(edges: .top)
    }
}

enum SettingsPage: String, CaseIterable, Sendable {
    case general, appearance, advanced
    var title: String { rawValue.capitalized }
}

/// One page: its rows on the window's background, 20 pt from the edges.
private struct Page<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) { content }
            .padding(Space.s5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A row's explanation under its control.
private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).coreFont(size: 12).foregroundStyle(GlassInk.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralPage: View {
    @AppStorage(MainWindow.alwaysFullScreenKey) private var alwaysFullScreen = false

    var body: some View {
        Page {
            SettingRow("Window", symbol: "macwindow") {
                CoreSwitch("Always full screen", isOn: $alwaysFullScreen)
                Spacer(minLength: 0)
            }
            Note(
                "Ainkrad opens in full screen at every launch. When this is on, it stays there: leaving full screen "
                    + "brings it back.")
        }
        .onChange(of: alwaysFullScreen) { MainWindow.settingChanged() }
    }
}

private struct AppearancePage: View {
    @AppStorage(AppTheme.key) private var theme = AppTheme.system
    @Environment(AccentPrefs.self) private var accent
    @Environment(LookPrefs.self) private var look
    @Environment(CustomWallpaper.self) private var wallpaper
    @State private var error: String?

    var body: some View {
        @Bindable var accent = accent
        @Bindable var look = look
        Page {
            SettingRow("Theme", symbol: "sun.max") {
                CoreSegmented(
                    "Theme",
                    segments: [
                        CoreSegment(AppTheme.system, "System"), CoreSegment(.night, "Night"),
                        CoreSegment(.day, "Day"),
                    ], selection: $theme)
                Spacer(minLength: 0)
            }
            SettingRow("Accent", symbol: "paintbrush") {
                CoreSelect(
                    nil, selection: $accent.accent, options: CoreAccent.allCases.map { CoreSelectOption($0, $0.title) })
            }
            SettingRow("Wallpaper", symbol: "photo") {
                wallpaperTile
                VStack(alignment: .leading, spacing: Space.s2) {
                    Button("Choose image…") { choose() }
                    Button("Use Ridge") {
                        wallpaper.useRidge()
                        error = nil
                    }
                    .disabled(wallpaper.image == nil)
                }
                .buttonStyle(CoreButtonStyle(.secondary))
                Spacer(minLength: 0)
            }
            if let error { CoreFieldError(error) }
            SettingRow("Surfaces", symbol: "square.on.square") {
                SurfaceModeTabs(mode: $look.mode)
                Spacer(minLength: 0)
            }
            SettingRow("Opacity", symbol: "square.dashed") {
                GlassSlider(value: $look.opacity, in: 0.05...1, low: "Clear", high: "Solid")
            }
            if look.mode == .blurred {
                SettingRow("Blur", symbol: "drop.halffull") {
                    GlassSlider(value: $look.blur, low: "Sharp", high: "Frosted")
                }
            }
        }
    }

    private var wallpaperTile: some View {
        Group {
            if let image = wallpaper.image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                WallpaperView(.ridge, thumb: true)
            }
        }
        .frame(width: 96, height: 60)
        .clipShape(coreShape(Radius.control))
        .accessibilityLabel(wallpaper.image == nil ? "Ridge" : "Your image")
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .heic]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Use image"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try wallpaper.choose(url)
            error = nil
        } catch {
            self.error = "That image can't be read. Choose a JPEG, PNG or HEIC file."
        }
    }
}

private struct AdvancedPage: View {
    private let keys: [(String, String)] =
        [("Go to or do…", "⌘K"), ("New AI Session", "⌘N"), ("New AI Session (advanced)…", "⌥⌘N")]
        + Route.allCases.map { ($0.title, $0.key) }
        + [("Hide or show labels", "⌃⌘S"), ("Settings", "⌘,")]

    var body: some View {
        Page {
            Text("Keyboard shortcuts").coreFont(size: MacTextSize.headline, weight: .semibold)
            VStack(spacing: Space.s1) {
                ForEach(keys, id: \.0) { title, key in
                    HStack {
                        Text(title)
                        Spacer(minLength: Space.s3)
                        CoreKeycap(key)
                    }
                    .frame(minHeight: MacSize.controlMd)
                }
            }
        }
    }
}
