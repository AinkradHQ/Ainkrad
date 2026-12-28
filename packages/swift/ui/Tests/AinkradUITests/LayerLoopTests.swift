#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import AinkradUI

/// A picture drawn once and moved by Core Animation: the drift and the bell's swing play on the layer, stop when asked,
/// and never take a click. In a window that is never ordered in.
@MainActor
struct LayerLoopTests {
    private func view() -> (LayerLoopView, NSWindow) {
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 120, height: 80), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = LayerLoopView(NSHostingView(rootView: AnyView(Color.red)))
        view.frame = CGRect(x: 0, y: 0, width: 36, height: 28)
        window.contentView?.addSubview(view)
        view.layout()
        return (view, window)
    }

    @Test func aDriftPlaysOnTheLayerAndStops() {
        let (view, window) = view()
        defer { window.close() }
        view.play(.drift(CGSize(width: 4, height: -2), seconds: 9))
        #expect(view.playing)
        view.play(nil)
        #expect(!view.playing)
        #expect(view.hitTest(.zero) == nil)
    }

    @Test func theBellSwingsInFourSecondsAndAgain() throws {
        let (view, window) = view()
        defer { window.close() }
        view.play(.bellSwing)
        let group = try #require(view.hosted.layer?.animation(forKey: LayerLoopView.key) as? CAAnimationGroup)
        #expect(group.repeatCount == .infinity)
        #expect(abs(group.duration - (CoreLayerMotion.restBefore + 0.6 + CoreLayerMotion.restAfter)) < 0.001)
    }

    @Test func aRippleGrowsAboutItsCentreAndFadesAgainAndAgain() throws {
        let (view, window) = view()
        defer { window.close() }
        view.play(.ripple(scale: 2, seconds: 3))
        let ring = try #require(view.hosted.layer?.animation(forKey: LayerLoopView.key) as? CAAnimationGroup)
        #expect(ring.repeatCount == .infinity && ring.duration == 3)
        let grow = try #require(ring.animations?.first as? CABasicAnimation)
        let grown = try #require(grow.toValue as? NSValue).caTransform3DValue
        // Twice the size, with the centre (18, 14) of the 36 × 28 layer where it was.
        let centre = CGPoint(x: 18, y: 14).applying(CATransform3DGetAffineTransform(grown))
        #expect(grown.m11 == 2 && grown.m22 == 2 && centre == CGPoint(x: 18, y: 14))
        let fade = try #require(ring.animations?.last as? CABasicAnimation)
        #expect(fade.keyPath == "opacity" && fade.toValue as? Int == 0)
    }

    /// Paused (the window unseen) or under Reduce Motion, the loop gets no motion: nothing plays. Skipped on a Mac with
    /// Reduce Motion on, where the unpaused case can't play either.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func pausedOrReducedItHoldsStill() async throws {
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 120, height: 80), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for paused in [false, true] {
            let host = NSHostingView(
                rootView: CoreLayerLoop(.drift(CGSize(width: 4, height: 0), seconds: 9)) { Color.red }
                    .corePausesLoops(paused).frame(width: 40, height: 40))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            // Wait for the state instead of a fixed time: a busy CI runner can take longer to start the layer.
            var loop: LayerLoopView?
            for _ in 0..<40 {
                loop = Self.find(LayerLoopView.self, in: host)
                if let loop, loop.playing == !paused { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(try #require(loop).playing == !paused)
        }
    }

    static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let hit = view as? T { return hit }
        for sub in view.subviews { if let hit = find(type, in: sub) { return hit } }
        return nil
    }
}
#endif
