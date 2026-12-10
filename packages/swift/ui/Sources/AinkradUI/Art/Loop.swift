import SwiftUI

/// A repeating loop's phase for as long as `on`: false, then `leg` to true, then back (by `leg` again when `reverses`,
/// at once otherwise), again and again. `start` offsets it (rings that follow each other). It never runs under Reduce
/// Motion: the caller draws the still look from `false`, or breathes.
///
/// Built on `PhaseAnimator`, which SwiftUI ends with the view. A hand-made `repeatForever` never ends: a view that held
/// one was never removed, and stayed on top of the window, invisible, taking every click (the lock screen, 2026-12-10).
struct LoopPhase<Content: View>: View {
    let on: Bool
    let leg: Animation
    let reverses: Bool
    let start: Duration
    @ViewBuilder let content: (Bool) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var started = false

    init(
        on: Bool, leg: Animation, reverses: Bool = false, start: Duration = .zero,
        @ViewBuilder content: @escaping (Bool) -> Content
    ) {
        self.on = on
        self.leg = leg
        self.reverses = reverses
        self.start = start
        self.content = content
    }

    var body: some View {
        Group {
            if on, !reduce, started {
                PhaseAnimator([false, true]) { phase in
                    content(phase)
                } animation: { phase in
                    phase || reverses ? leg : nil
                }
            } else {
                content(false)
            }
        }
        .task(id: on && !reduce) {
            started = false
            guard on, !reduce else { return }
            if start > .zero { try? await Task.sleep(for: start) }
            started = !Task.isCancelled
        }
    }
}
