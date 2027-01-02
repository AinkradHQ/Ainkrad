import AinkradUI
import AppKit
import SwiftUI
import WebKit

@testable import AinkradMac

/// A picture of a view in a window off the screen, web views included: `cacheDisplay` draws AppKit and SwiftUI but not
/// a web view's content, so each web view's own snapshot stands in for it while the picture is taken.
@MainActor
enum WindowShot {
    /// The pictures folder (`TEST_RUNNER_AINKRAD_SHOTS=… ak test mac`), made once: the suite that drew first wrote
    /// into a folder that was not there yet (2027-01-02).
    private static let folderMade: Void = {
        guard let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }()

    static func png(_ view: NSView) async throws -> Data? {
        _ = folderMade
        var standIns: [NSView] = []
        for web in webViews(in: view) where !web.isHidden && web.window != nil {
            let picture = try await web.takeSnapshot(configuration: nil)
            let image = NSImageView(frame: web.frame)
            image.image = picture
            image.imageScaling = .scaleAxesIndependently
            image.autoresizingMask = web.autoresizingMask
            web.superview?.addSubview(image, positioned: .above, relativeTo: web)
            standIns.append(image)
        }
        defer { standIns.forEach { $0.removeFromSuperview() } }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    /// Draws `root` in a window off the screen, lets it settle, and writes `name-<width>-<night|day>.png` into the
    /// pictures folder.
    static func write(_ root: some View, as name: String, width: CGFloat, height: CGFloat, night: Bool) async throws {
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: height), styleMask: [.borderless],
            backing: .buffered, defer: false)
        // Closed here, released by Swift: AppKit must not release it too.
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: root.coreTheme().frame(width: width, height: height))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(800))
        guard let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"], let png = try await png(host) else {
            return
        }
        try png.write(
            to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(Int(width))-\(night ? "night" : "day").png"))
    }

    private static func webViews(in view: NSView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap(webViews)
    }

    /// Offscreen windows don't animate: the page's transitions would stay at their first frame (handles never fade
    /// in). Pictures show every motion at its end.
    static func stillPage(_ host: NoteEditorHost) async {
        await host.ready()
        _ = try? await host.webView.callAsyncJavaScript(
            """
            if (!document.getElementById('still')) {
              const s = document.createElement('style'); s.id = 'still'
              s.textContent = '*,*::before,*::after{transition:none!important;animation:none!important}'
              document.head.append(s)
            }
            """, arguments: [:], in: nil, contentWorld: .page)
    }
}
