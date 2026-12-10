import AinkradUI
import AppKit
import SwiftUI

/// The wallpaper behind the strip: the chosen wallpaper (`Wallpapers`), drifting slowly (48 s each way, scale to 1.05). Reduce
/// Motion holds it still. Never cursor-driven.
struct DesktopWallpaper: View {
    @Environment(Wallpapers.self) private var wallpapers
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var drift = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let h = g.size.height
            picture
                // 3 % bleed on every side, as the mockup's `inset: -3%`, so the drift never shows an edge.
                .frame(width: w * 1.06, height: h * 1.06)
                .clipped()
                .scaleEffect(drift ? 1.05 : 1)
                // grid: ok motion
                .offset(x: -w * 0.03 - (drift ? w * 0.01 : 0), y: -h * 0.03 - (drift ? h * 0.006 : 0))
                .animation(reduce ? nil : .easeInOut(duration: 48).repeatForever(autoreverses: true), value: drift)
        }
        .clipped()
        .ignoresSafeArea()
        .task(id: reduce) { drift = !reduce }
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
