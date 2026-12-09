import AinkradUI
import AppKit
import Observation
import SwiftUI

/// The person's own desktop image (Settings, Appearance, "Choose image…"). The file is copied into Application Support
/// so it survives the original being moved; one image serves night and day. Anything unreadable falls back to Ridge.
/// ponytail: app-side until AinkradUI's `CoreWallpaper` gains a `.custom` case.
@MainActor @Observable
final class CustomWallpaper {
    static let shared = CustomWallpaper()
    static let key = "mac.wallpaper.custom"
    static let types = ["jpg", "jpeg", "png", "heic"]

    /// The image in force; nil draws Ridge.
    private(set) var image: NSImage?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let folder: URL

    init(defaults: UserDefaults = .standard, folder: URL = CustomWallpaper.defaultFolder) {
        self.defaults = defaults
        self.folder = folder
        load()
    }

    static var defaultFolder: URL {
        URL.applicationSupportDirectory.appending(path: "Ainkrad/Wallpaper", directoryHint: .isDirectory)
    }

    /// Reads the remembered file. Missing or unreadable: forget it, silently, and Ridge shows.
    func load() {
        guard let name = defaults.string(forKey: Self.key) else {
            image = nil
            return
        }
        image = NSImage(contentsOf: folder.appending(path: name))
        if image == nil { defaults.removeObject(forKey: Self.key) }
    }

    enum ChooseError: Error { case unreadable }

    /// Copies `source` in and makes it the desktop. The previous custom file is removed.
    func choose(_ source: URL) throws {
        let ext = source.pathExtension.lowercased()
        guard Self.types.contains(ext) else { throw ChooseError.unreadable }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "custom-\(UUID().uuidString).\(ext)"
        let target = folder.appending(path: name)
        try FileManager.default.copyItem(at: source, to: target)
        guard let img = NSImage(contentsOf: target), img.isValid else {
            try? FileManager.default.removeItem(at: target)
            throw ChooseError.unreadable
        }
        removeFile()
        defaults.set(name, forKey: Self.key)
        image = img
    }

    /// Back to Ridge.
    func useRidge() {
        removeFile()
        defaults.removeObject(forKey: Self.key)
        image = nil
    }

    private func removeFile() {
        guard let name = defaults.string(forKey: Self.key) else { return }
        try? FileManager.default.removeItem(at: folder.appending(path: name))
    }
}

/// The desktop behind the islands: the custom image or Ridge, drifting slowly (48 s each way, scale to 1.05). Reduce
/// Motion holds it still. Never cursor-driven.
struct DesktopWallpaper: View {
    @Environment(CustomWallpaper.self) private var custom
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
        if let image = custom.image {
            Image(nsImage: image).resizable().scaledToFill()
        } else {
            WallpaperView(.ridge)
        }
    }
}
