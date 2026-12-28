import SwiftUI

/// A repeating loop's phase for as long as `on`: false, then `leg` to true, then back (by `leg` again when `reverses`,
/// at once otherwise), again and again; with `every`, one pass per `every` and still in between (an accent that would cost
/// a third of a core run back to back). `start` offsets it (rings that follow each other). It never runs under Reduce
/// Motion, nor while loops are paused (`coreLoopsPaused`): the caller draws the still look from `false`.
///
/// Built on `PhaseAnimator`, which SwiftUI ends with the view. A hand-made `repeatForever` never ends: a view that held
/// one was never removed, and stayed on top of the window, invisible, taking every click (the lock screen, 2026-12-10).
struct LoopPhase<Content: View>: View {
    let on: Bool
    let leg: Animation
    let reverses: Bool
    let start: Duration
    let every: Duration?
    @ViewBuilder let content: (Bool) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// The window hidden or covered, or this part off screen: the loop rests on `false`.
    @Environment(\.coreLoopsPaused) private var paused
    @State private var started = false
    /// Counts the passes of an `every` loop: each one runs the phases once.
    @State private var beat = 0

    init(
        on: Bool, leg: Animation, reverses: Bool = false, start: Duration = .zero, every: Duration? = nil,
        @ViewBuilder content: @escaping (Bool) -> Content
    ) {
        self.on = on
        self.leg = leg
        self.reverses = reverses
        self.start = start
        self.every = every
        self.content = content
    }

    private var running: Bool { on && !reduce && !paused }

    var body: some View {
        Group {
            if running, started, every != nil {
                PhaseAnimator([false, true], trigger: beat) { phase in
                    content(phase)
                } animation: { phase in
                    phase || reverses ? leg : nil
                }
            } else if running, started {
                PhaseAnimator([false, true]) { phase in
                    content(phase)
                } animation: { phase in
                    phase || reverses ? leg : nil
                }
            } else {
                content(false)
            }
        }
        .task(id: running) {
            started = false
            guard running else { return }
            if start > .zero { try? await Task.sleep(for: start) }
            started = !Task.isCancelled
            guard let every else { return }
            // The first pass a second in: a beat that changes as the animator appears isn't a change to it.
            var wait = Duration.seconds(1)
            while !Task.isCancelled {
                try? await Task.sleep(for: wait)
                beat += 1
                wait = every
            }
        }
    }
}
