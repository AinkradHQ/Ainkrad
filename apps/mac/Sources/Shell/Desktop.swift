import AinkradUI
import AppKit
import SwiftUI

/// The wallpaper behind the strip: the chosen wallpaper (`Wallpapers`), still, filling the window. Never animated
/// (Ahmed, 2026-12-12): a drift loop around it also animated every resize, and the wallpaper lagged behind the window.
struct DesktopWallpaper: View {
    @Environment(Wallpapers.self) private var wallpapers
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Color.clear
            .overlay { picture }
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }

    @ViewBuilder private var picture: some View {
        if let image = wallpapers.image(for: CoreTheme(scheme)) {
            Image(nsImage: image).resizable().scaledToFill()
        } else if case .builtIn(let wall) = wallpapers.choice {
            WallpaperView(wall)
        }
    }
}
