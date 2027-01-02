import AppKit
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
