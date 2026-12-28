import Observation
import SwiftUI

#if os(macOS)
import AppKit
/// The platform's image type, for the wallpapers.
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

extension PlatformImage {
    static func load(_ url: URL) -> PlatformImage? {
        #if os(macOS)
        NSImage(contentsOf: url)
        #else
        UIImage(contentsOfFile: url.path)
        #endif
    }
}

extension Image {
    init(platform image: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: image)
        #else
        self.init(uiImage: image)
        #endif
    }
}

/// The desktop background (Ahmed, 2026-11-15): Settings, Appearance. Twenty-four wallpapers, twelve photos and twelve
/// rendered landscapes, each with a night and a day version; Sky and Plain after them. The images are not in this
/// package: they load from the app bundle (`Bundle.main`) as `wall-<name>-<night|day>.heic` (5K) and `-thumb.jpg`, plus the
/// Sky's `HomeSky` and `HomeSkyDay` images. Which of them an app ships, and its default, are the app's call (the Mac app
/// ships every preview and Tide in full, and downloads the rest on first pick).
///
/// Added in 0.10 (E2-7, D-12). Photos: free to use under the Unsplash License (unsplash.com/license), no people, graded
/// to a night and a day version and cropped to 16:10. Source page, photographer:
/// - reef: unsplash.com/photos/HYHYGLs-Rp8, NEOM (images.unsplash.com/photo-1708649290066-5f617003b93f)
/// - lavender: unsplash.com/photos/nD9tEn63suc, Antony BEC (photo-1600759487717-62bbb608106e)
/// - glacier: unsplash.com/photos/9K7780JqW5Q, Pavol Svantner (photo-1619165822011-f5f9e5f7bd97)
/// - bloom: unsplash.com/photos/TzoWpI57mGw, Fred Amini (photo-1774479341808-def72e8236ac)
/// - aurora: unsplash.com/photos/LtnPejWDSAY, Lightscape (photo-1531366936337-7c912a4589a7)
/// - canyon: unsplash.com/photos/RYtiT3b7XW4, Peter Olexa (photo-1599496507927-9056debd0f0a)
/// Rendered (dusk, lagoon, ember, zenith, orchid, crimson) are procedural, made by `scripts/gen-wallpapers.py`.
public enum CoreWallpaper: String, CaseIterable, Sendable {
    case ridge, lake, mirage, forest, tide, coast, meadow, peaks, mirror, dunes, mesa, hills
    case reef, lavender, glacier, bloom, aurora, canyon, dusk, lagoon, ember, zenith, orchid, crimson
    case sky, plain

    public static let standard = CoreWallpaper.ridge

    public var title: String { rawValue.capitalized }
    /// Drawn from files: every case but Sky and Plain.
    var isFile: Bool { self != .sky && self != .plain }
}

/// Decoded wallpapers, kept so a redraw never decodes again. A full image is ~37 MB decoded: the cache holds at most the
/// two in view (night and day), and only the ones actually shown are loaded. Thumbnails are small and cost nothing.
@MainActor
enum WallpaperCache {
    private static let images: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.totalCostLimit = 2
        return cache
    }()
    static func image(_ wall: CoreWallpaper, theme: CoreTheme, thumb: Bool) -> PlatformImage? {
        let name = "wall-\(wall.rawValue)-\(theme.rawValue)\(thumb ? "-thumb" : "")"
        if let hit = images.object(forKey: name as NSString) { return hit }
        guard let url = Bundle.main.url(forResource: name, withExtension: thumb ? "jpg" : "heic"),
            let img = PlatformImage.load(url)
        else { return nil }
        images.setObject(img, forKey: name as NSString, cost: thumb ? 0 : 1)
        return img
    }
}

/// The chosen wallpaper, Settings, Appearance.
@MainActor @Observable
public final class WallpaperPrefs {
    public static let shared = WallpaperPrefs()
    public var choice: CoreWallpaper { didSet { store.set(choice, "look.wallpaper") } }
    @ObservationIgnored private let store: PrefsStore

    init(defaults: UserDefaults = .standard) {
        store = PrefsStore(defaults)
        choice = store.get("look.wallpaper", or: .standard)
    }
}

/// The wallpaper in force, filling its space. `choice` and `theme` are for thumbnails (`thumb` loads the small file); nil
/// follows the setting and the appearance it is drawn in.
public struct WallpaperView: View {
    let choice: CoreWallpaper?
    let theme: CoreTheme?
    let thumb: Bool
    @Environment(\.colorScheme) private var scheme
    /// Outside `coreTheme()` there is none: the standard wallpaper.
    @Environment(WallpaperPrefs.self) private var prefs: WallpaperPrefs?
    public init(_ choice: CoreWallpaper? = nil, theme: CoreTheme? = nil, thumb: Bool = false) {
        self.choice = choice
        self.theme = theme
        self.thumb = thumb
    }

    public var body: some View {
        let theme = theme ?? CoreTheme(scheme)
        let wall = choice ?? prefs?.choice ?? .standard
        Color.clear.overlay {
            if wall.isFile, let img = WallpaperCache.image(wall, theme: theme, thumb: thumb) {
                Image(platform: img).resizable().scaledToFill()
            } else if wall == .sky {
                Image(theme == .day ? "HomeSkyDay" : "HomeSky", bundle: .main).resizable().scaledToFill()
                    .overlay(theme == .day ? Palette.day.skyVeil : .clear)
            } else {
                // Plain: neutral graphite and paper, as on ainkrad.io.
                theme == .day
                    ? Color(red: 0.949, green: 0.953, blue: 0.961) : Color(red: 0.055, green: 0.059, blue: 0.067)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}
