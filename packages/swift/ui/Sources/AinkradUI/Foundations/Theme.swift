import SwiftUI

extension EnvironmentValues {
    /// Set by `coreTheme()` from the colour scheme.
    @Entry public var corePalette: Palette = .night
    /// Reduce Transparency, as `coreTheme()` read it (or forced by the gallery): surfaces go solid.
    @Entry public var coreSolidOnly = false
}

private struct CoreThemeModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func body(content: Content) -> some View {
        // The app-level settings, the one place that reads the shared instances: injected for every view below.
        let accent = AccentPrefs.shared
        let look = LookPrefs.shared
        let textSize = TextSizePrefs.shared
        var palette = Palette(CoreTheme(scheme)).contrast(contrast)
        palette.accent = accent.accent
        return
            content
            // Every open dropdown is drawn here, above all content (Ahmed, 2026-11-15). First, so the theme below (palette,
            // ink, tint, font) reaches the menus too: attached last, they were drawn in the night palette by day.
            .coreMenuLayer()
            .coreFont(size: MacTextSize.body)
            .environment(\.corePalette, palette)
            .environment(\.coreLook, look.look)
            .environment(\.coreSolidOnly, reduceTransparency)
            .environment(accent)
            .environment(look)
            .environment(WindowLookPrefs.shared)
            .environment(textSize)
            .environment(WallpaperPrefs.shared)
            .foregroundStyle(palette.text)
            // System controls (switches, sliders, pickers, glass buttons) follow the accent, never the Mac's accent colour.
            .tint(palette.accent.fill)
            // No focus rings anywhere (Ahmed, 2026-11-05): the system ring and our own both stay off. Keyboard focus
            // still moves; the focused control is the one that answers Space and Return.
            .focusEffectDisabled()
    }
}

extension View {
    /// Apply once near the root: night when the system is dark, day ("Light" to people) otherwise. It injects the
    /// palette, the Look and the app-level settings (`AccentPrefs`, `LookPrefs`, `TextSizePrefs`, `WallpaperPrefs`);
    /// views outside it draw the defaults.
    public func coreTheme() -> some View { modifier(CoreThemeModifier()) }
}

/// A rounded rectangle at a token radius. The only shape the system draws.
public func coreShape(_ radius: CGFloat) -> RoundedRectangle {
    RoundedRectangle(cornerRadius: radius, style: .continuous)
}
