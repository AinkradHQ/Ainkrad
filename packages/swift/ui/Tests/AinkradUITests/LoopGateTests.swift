#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import AinkradUI

/// Loops pause where nobody sees them: an inner part can pause its own, never resume what an outer part paused.
@MainActor
struct LoopGateTests {
    final class Probes { var paused: [Int: Bool] = [:] }

    struct Probe: View {
        let seen: Probes
        let id: Int
        @Environment(\.coreLoopsPaused) private var paused
        var body: some View {
            Color.clear.onAppear { seen.paused[id] = paused }
        }
    }

    @Test func anInnerPartNeverResumesWhatAnOuterPartPaused() async throws {
        let seen = Probes()
        let view = NSHostingView(
            rootView: VStack {
                Probe(seen: seen, id: 0)
                Probe(seen: seen, id: 1).corePausesLoops(true)
                Probe(seen: seen, id: 2).corePausesLoops(false)
                VStack { Probe(seen: seen, id: 3).corePausesLoops(false) }.corePausesLoops(true)
            })
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 200), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        for _ in 0..<40 where seen.paused.count < 4 {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(seen.paused == [0: false, 1: true, 2: false, 3: true], "\(seen.paused)")
    }

    /// Busy feedback breathes under Reduce Motion too (opacity only), and never while nobody can see it.
    @Test func breathingKeepsGoingUnderReduceMotionButNotUnseen() {
        #expect(Breathing.runs(on: true, paused: false, reduce: true))
        #expect(Breathing.runs(on: true, paused: false, reduce: false))
        #expect(!Breathing.runs(on: true, paused: true, reduce: true))
        #expect(!Breathing.runs(on: false, paused: false, reduce: false))
    }

    @Test func aWindowIsSeenOnlyShownUnminimisedAndVisible() {
        #expect(LoopSight.seen(appHidden: false, minimised: false, visible: true))
        #expect(!LoopSight.seen(appHidden: true, minimised: false, visible: true))
        #expect(!LoopSight.seen(appHidden: false, minimised: true, visible: true))
        #expect(!LoopSight.seen(appHidden: false, minimised: false, visible: false))
    }

    /// The window covered: loops pause; uncovered: they run again. The window server's word stands in through
    /// `LoopSight.visible`, and the window is never ordered in.
    @Test func loopsPauseWhileTheWindowIsCoveredAndRunAgain() async throws {
        var visible = true
        LoopSight.visible = { _ in visible }
        defer { LoopSight.visible = { $0.occlusionState.contains(.visible) } }
        let seen = Seen()
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 100, height: 100), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: Watch(seen: seen).coreLoopsFollowWindow())
        #expect(await wait { seen.last == false }, "seen at first")
        visible = false
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(await wait { seen.last == true }, "covered: paused")
        visible = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(await wait { seen.last == false }, "uncovered: running")
    }

    final class Seen { var last: Bool? }

    struct Watch: View {
        let seen: Seen
        @Environment(\.coreLoopsPaused) private var paused
        var body: some View {
            Color.clear.frame(width: 10, height: 10)
                .onChange(of: paused, initial: true) { _, now in seen.last = now }
        }
    }

    private func wait(_ done: () -> Bool) async -> Bool {
        for _ in 0..<80 {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return done()
    }
}
#endif
