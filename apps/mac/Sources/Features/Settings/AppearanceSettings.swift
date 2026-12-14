import AinkradUI
import AppKit
import SwiftUI

/// Night, day, or whatever the Mac uses. Applied to the whole app (`NSApp.appearance`).
enum AppTheme: String, Sendable {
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

/// Appearance: Look (theme, accent, glass) and Wallpaper.
struct AppearanceSettings: View {
    let tab: SettingsTab

    var body: some View {
        switch tab {
        case .look: LookTab()
        case .wallpaper: WallpaperTab()
        }
    }
}

private struct LookTab: View {
    @AppStorage(AppTheme.key) private var theme = AppTheme.system
    @Environment(AccentPrefs.self) private var accent
    @Environment(LookPrefs.self) private var look
    @Environment(TextSizePrefs.self) private var textSize
    @Environment(\.colorScheme) private var scheme

    private static let scales: [Double] = [0.8, 0.9, 1, 1.1, 1.25, 1.5]

    var body: some View {
        @Bindable var accent = accent
        @Bindable var look = look
        @Bindable var textSize = textSize
        VStack(spacing: Space.s4) {
            GlassSection(
                "Night or day", sub: "Every window, the strip and the menus", symbol: "circle.lefthalf.filled",
                hue: .accent, index: 0
            ) {
                Text(caption).coreFont(size: MacTextSize.meta, weight: .semibold).foregroundStyle(GlassInk.secondary)
            } content: {
                // The mockup's live mini desktop beside the choices: it re-themes and takes the accent at once.
                CorePreviewSplit {
                    HStack(alignment: .top, spacing: Space.s3) {
                        ForEach([AppTheme.night, .day, .system], id: \.self) { choice in
                            ThemeTile(choice: choice, selected: theme == choice) {
                                withAnimation(Motion.out(Motion.ui)) { theme = choice }
                            }
                        }
                    }
                } preview: {
                    MiniDesktop(theme: shownTheme, accent: accent.accent.fill)
                }
            }
            GlassSection(
                "Accent", sub: "Selection, the main button and switches. Status colours stay as they are.",
                symbol: "paintbrush", hue: .accent, index: 1
            ) {
                Text(accent.accent.title).coreFont(size: MacTextSize.meta, weight: .semibold)
                    .foregroundStyle(GlassInk.secondary).contentTransition(.opacity)
            } content: {
                CoreAccentPicker(selection: $accent.accent)
            }
            GlassSection(
                "Text size", sub: "How large the words are in every window. 100% is the usual size.",
                symbol: "textformat.size", hue: .accent, index: 2
            ) {
                Text(textSize.scale.formatted(.percent.precision(.fractionLength(0))))
                    .coreFont(size: MacTextSize.meta, weight: .semibold).foregroundStyle(GlassInk.secondary)
            } content: {
                CoreSegmented(
                    "Text size",
                    segments: Self.scales.map { CoreSegment($0, $0.formatted(.percent.precision(.fractionLength(0)))) },
                    selection: $textSize.scale, fill: true)
            }
            GlassSection(
                "Content background", sub: "Inside every pane, dialog, pop-up and menu.", symbol: "square.on.square",
                hue: .accent, index: 3
            ) {
                SurfaceModeTabs(mode: $look.mode)
            } content: {
                VStack(alignment: .leading, spacing: Space.s3) {
                    GlassSlider(value: $look.opacity, in: 0.05...1, low: "See-through", high: "Solid")
                    if look.mode == .blurred {
                        GlassSlider(value: $look.blur, in: 0...1, low: "Sharp", high: "Soft")
                    }
                }
            }
            AlwaysFullScreenSection(index: 4)
            SettingsPlaceSection(index: 5)
        }
    }

    /// The theme the mini desktop shows: the one picked, or the Mac's.
    private var shownTheme: CoreTheme {
        switch theme {
        case .night: .night
        case .day: .day
        case .system: scheme == .dark ? .night : .day
        }
    }

    /// What the window shows right now.
    private var caption: String {
        let now = scheme == .dark ? "night" : "day"
        return theme == .system ? "Following your Mac: showing \(now) now" : "Showing \(now) now"
    }
}

/// One theme as a sky tile with its name and a line; the chosen one sits on the selection fill with a check.
private struct ThemeTile: View {
    let choice: AppTheme
    let selected: Bool
    let action: () -> Void
    @Environment(AccentPrefs.self) private var accent

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Space.s2) {
                thumb
                    .frame(maxWidth: .infinity).frame(height: 120)
                    .clipShape(coreShape(Radius.cardMac))
                    .overlay(alignment: .topTrailing) {
                        if selected { CoreSelectedCheck(accent: accent.accent, chip: true).padding(Space.s2) }
                    }
                Text(choice.tileTitle).coreFont(size: MacTextSize.headline, weight: .semibold)
                Text(choice.line).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.secondary)
            }
            .padding(Space.s2)
        }
        .buttonStyle(CoreQuietButtonStyle(selected: selected, radius: Radius.pane))
        .animation(Motion.out(Motion.ui), value: selected)
        .accessibilityLabel(choice.tileTitle)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var thumb: some View {
        switch choice {
        case .night: WallpaperView(.tide, theme: .night, thumb: true)
        case .day: WallpaperView(.tide, theme: .day, thumb: true)
        case .system:
            ZStack {
                WallpaperView(.tide, theme: .night, thumb: true)
                Image(systemName: "laptopcomputer").font(.system(size: 34, weight: .light)).foregroundStyle(.white)
            }
        }
    }
}

extension AppTheme {
    fileprivate var tileTitle: String {
        switch self {
        case .system: "Follow the Mac"
        case .night: "Night"
        case .day: "Day"
        }
    }

    fileprivate var line: String {
        switch self {
        case .system: "Light or dark, as your Mac is set."
        case .night: "Always night."
        case .day: "Always day."
        }
    }
}
