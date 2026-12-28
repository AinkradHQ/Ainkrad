#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import AinkradUI

/// A live dot breathes on Core Animation, never through SwiftUI updates: the animation sits on its layer, and a dot
/// at rest has none.
@MainActor
struct BreathingDotTests {
    @Test func aLiveDotBreathesOnItsLayer() {
        let dot = BreathingDotView()
        dot.set(color: .systemGreen, radius: 2, period: 1.4)
        #expect(dot.breathing)
        let breath = dot.layer?.animation(forKey: BreathingDotView.key) as? CABasicAnimation
        #expect(breath?.keyPath == "opacity" && breath?.repeatCount == .infinity && breath?.autoreverses == true)
        dot.set(color: .systemGreen, radius: 2, period: 0)
        #expect(!dot.breathing, "at rest: no animation left running")
    }

    @Test func aDotNeverTakesAClick() {
        #expect(BreathingDotView().hitTest(.zero) == nil)
    }
}
#endif
