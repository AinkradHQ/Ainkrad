import AinkradUI
import SwiftUI

/// "Always full screen": the window goes back to full screen whenever it leaves. A card of Appearance → Look; `index`
/// is its place in the page's entrance.
struct AlwaysFullScreenSection: View {
    let index: Int
    @AppStorage(MainWindow.alwaysFullScreenKey) private var alwaysFullScreen = false

    var body: some View {
        GlassSection(
            "Always full screen", sub: "Ainkrad opens in full screen; leaving it brings it back.",
            symbol: "arrow.up.left.and.arrow.down.right", hue: .accent, index: index
        ) {
            CoreSwitch(isOn: $alwaysFullScreen).accessibilityLabel("Always full screen")
        } content: {
            EmptyView()
        }
        .onChange(of: alwaysFullScreen) { MainWindow.settingChanged() }
    }
}

/// Where Settings open: over the screen, or as a window on the strip. A card of Appearance → Look.
struct SettingsPlaceSection: View {
    let index: Int
    @AppStorage(SettingsPlace.key) private var place = SettingsPlace.overlay

    var body: some View {
        GlassSection(
            "Open Settings", sub: "Over the screen, or as a window beside your other windows.",
            symbol: "macwindow", hue: .accent, index: index
        ) {
            CoreSegmented(
                "Open Settings",
                segments: [
                    CoreSegment(SettingsPlace.overlay, "Overlay", symbol: "square.on.square"),
                    CoreSegment(.window, "Window", symbol: "macwindow"),
                ],
                selection: $place)
        } content: {
            EmptyView()
        }
    }
}
