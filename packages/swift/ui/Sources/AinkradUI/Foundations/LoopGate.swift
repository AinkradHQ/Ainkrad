import SwiftUI

#if os(macOS)
import AppKit
#endif

extension EnvironmentValues {
    /// Loops stop: the window is hidden or covered, or this part of it is off screen (a window on another page of the
    /// strip). Every loop SwiftUI draws (`coreBreathing`, `LoopPhase`, a busy bar, an app's clock-drawn motion) reads it:
    /// each frame of one re-renders the whole window, so a loop nobody sees must not run.
    @Entry public var coreLoopsPaused = false
}

extension View {
    /// Pauses this part's loops while `paused`; never resumes what an outer part paused.
    public func corePausesLoops(_ paused: Bool) -> some View {
        transformEnvironment(\.coreLoopsPaused) { $0 = $0 || paused }
    }

    /// Pauses every loop inside while the window is hidden, minimised or covered by other windows. Put it once on a
    /// window's root.
    public func coreLoopsFollowWindow() -> some View { modifier(FollowWindow()) }
}

private struct FollowWindow: ViewModifier {
    @State private var unseen = false

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .corePausesLoops(unseen)
            .background(WindowSeen { unseen = !$0 })
        #else
        content
        #endif
    }
}

#if os(macOS)
/// Whether a window can be seen: its app not hidden, the window not minimised, and some of it visible on a screen.
enum LoopSight {
    static func seen(appHidden: Bool, minimised: Bool, visible: Bool) -> Bool { !appHidden && !minimised && visible }

    /// Whether some of the window shows on a screen (its occlusion state); tests stand in for the window server.
    @MainActor static var visible: (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) }
}

/// Says whether its window can be seen (`LoopSight`), again whenever the window or the app says it changed.
private struct WindowSeen: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> SeenView { SeenView() }
    func updateNSView(_ view: SeenView, context: Context) { view.changed = changed }

    final class SeenView: NSView {
        var changed: (Bool) -> Void = { _ in }
        private var seen: Bool?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            let names: [(Notification.Name, AnyObject?)] = [
                (NSWindow.didChangeOcclusionStateNotification, window),
                (NSWindow.didMiniaturizeNotification, window), (NSWindow.didDeminiaturizeNotification, window),
                (NSApplication.didHideNotification, nil), (NSApplication.didUnhideNotification, nil),
            ]
            observers = names.map { name, object in
                NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.look() }
                }
            }
            look()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func look() {
            guard let window else { return }
            let now = LoopSight.seen(
                appHidden: NSApp?.isHidden ?? false, minimised: window.isMiniaturized,
                visible: LoopSight.visible(window))
            guard now != seen else { return }
            seen = now
            // After the update that moved the view: a state change inside it would be dropped.
            let changed = changed
            Task { @MainActor in changed(now) }
        }
    }
}
#endif

/// A clock that redraws `content` every `seconds` (a "Working · 12 s" count), resting while loops are paused: each tick
/// re-renders the whole window, so one nobody sees must not tick.
public struct CoreTicking<Content: View>: View {
    let seconds: Double
    @ViewBuilder let content: (Date) -> Content
    @Environment(\.coreLoopsPaused) private var paused

    public init(every seconds: Double = 1, @ViewBuilder content: @escaping (Date) -> Content) {
        self.seconds = seconds
        self.content = content
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: paused ? 3600 : seconds)) { context in content(context.date) }
    }
}
