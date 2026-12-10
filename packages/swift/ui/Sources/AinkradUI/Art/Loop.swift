import SwiftUI

/// A repeating loop's phase: false, then animated to true by `animation` (usually `repeatForever`), for as long as `on`.
/// It starts over cleanly each time `on` turns true, and never runs under Reduce Motion (the caller draws the still
/// look, or breathes). The parts of a picture (float, ripple, pulse, glint, search bars) are all built on it.
struct LoopPhase<Content: View>: View {
    let on: Bool
    let animation: Animation
    @ViewBuilder let content: (Bool) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var phase = false

    var body: some View {
        content(phase)
            .task(id: on && !reduce) {
                withAnimation(nil) { phase = false }
                guard on, !reduce else { return }
                // One frame first, so the reset lands before the loop starts from it.
                try? await Task.sleep(for: .milliseconds(30))
                withAnimation(animation) { phase = true }
            }
    }
}
