import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// The map's pulses play on Core Animation (no SwiftUI update per frame), and only while the map moves.
@MainActor
struct MapPulsesTests {
    @Test func theMapsPulsesSlideOnTheirLayersOnlyWhileTheMapMoves() {
        let view = PacketsView()
        let run = PacketsView.Run(from: .zero, to: CGPoint(x: 200, y: 0), count: 3, moving: true)
        view.set(run, color: CGColor(gray: 1, alpha: 1))
        #expect(view.layer?.sublayers?.count == 3 && view.playing == 3)
        var resting = run
        resting.moving = false
        view.set(resting, color: CGColor(gray: 1, alpha: 1))
        #expect(view.layer?.sublayers?.count == 3 && view.playing == 0, "resting: they hold where they are")
        #expect(PacketsView.fade(0) == 0 && PacketsView.fade(0.5) == 0.9)
    }

    /// AppKit drops a layer's animations when its view leaves a window: back in one, the pulses play again.
    @Test func thePulsesStartAgainInAWindow() {
        let view = PacketsView()
        view.set(PacketsView.Run(from: .zero, to: CGPoint(x: 200, y: 0), count: 2, moving: true), color: .white)
        view.layer?.sublayers?.forEach { $0.removeAllAnimations() }
        #expect(view.playing == 0)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 300, height: 100), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(view)
        #expect(view.playing == 2)
    }
}
