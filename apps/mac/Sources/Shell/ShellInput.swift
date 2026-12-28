import AinkradUI
import AppKit
import SwiftUI

/// A two-finger sideways swipe on the trackpad moves one screen: past 60 pt of travel, once per swipe. Only while the
/// strip is in front (`active`); under an overlay every scroll goes to the overlay. The scroll still reaches the view
/// under the pointer, and a swipe that starts over something that scrolls sideways is left to it.
struct SwipeCatcher: NSViewRepresentable {
    let active: Bool
    let step: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView {
        context.coordinator.step = step
        context.coordinator.active = active
        context.coordinator.start()
        return NSView()
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.step = step
        context.coordinator.active = active
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor final class Coordinator {
        var step: (Int) -> Void = { _ in }
        var active = true
        private var monitor: Any?
        private var travel: CGFloat = 0
        private var fired = false
        /// This swipe began over a view that scrolls sideways: it is that view's.
        private var ignored = false

        func start() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// True when the event moved the strip (and is used up).
        private func handle(_ event: NSEvent) -> Bool {
            guard active, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return false }
            if event.phase.contains(.began) {
                travel = 0
                fired = false
                ignored = Self.scrollsSideways(under: event)
            }
            guard !ignored, !fired, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return false }
            travel += event.scrollingDeltaX
            guard abs(travel) > 60 else { return false }
            fired = true
            // Natural scrolling: fingers moving left (negative) bring the next screen in from the right.
            step(travel < 0 ? 1 : -1)
            return true
        }

        /// Whether the pointer is over a scroll view whose content is wider than it.
        private static func scrollsSideways(under event: NSEvent) -> Bool {
            guard let content = event.window?.contentView else { return false }
            var view = content.hitTest(content.convert(event.locationInWindow, from: nil))
            while let current = view {
                if let scroll = current as? NSScrollView, let document = scroll.documentView,
                    document.frame.width > scroll.contentView.bounds.width + 1
                {
                    return true
                }
                view = current.superview
            }
            return false
        }
    }
}

/// The commands that must leave text fields alone (`ShellShortcut.outsideText`: ⌘← ⌘→ and the other arrow keys), at the
/// keys the person gave them, and Esc, which leaves full screen or the overview: the last of `CoreEscape`'s closers, so
/// a dropdown or an overlay closes first. A key monitor instead of menu items: a
/// menu would take ⌘← ⌘→ (start and end of line) from every text field, so these act only while no text is edited.
struct ShellKeys: NSViewRepresentable {
    let shell: ShellModel

    func makeCoordinator() -> Coordinator { Coordinator(shell: shell) }
    func makeNSView(context: Context) -> NSView {
        context.coordinator.start()
        return NSView()
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor final class Coordinator {
        private let shell: ShellModel
        private var monitor: Any?
        private var escape: Int?

        init(shell: ShellModel) { self.shell = shell }

        func start() {
            // While the Keyboard page records a shortcut, Esc is its "cancel".
            escape = CoreEscape.shared.push { [weak shell] in
                !ShortcutStore.shared.recording && (shell?.back() ?? false)
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let escape { CoreEscape.shared.remove(escape) }
            escape = nil
        }

        /// True when the key was used.
        private func handle(_ event: NSEvent) -> Bool {
            let store = ShortcutStore.shared
            // The Keyboard page is taking keys for a shortcut.
            guard !store.recording else { return false }
            guard !(event.window?.firstResponder is NSText), let combo = KeyCombo(event: event),
                let command = store.command(for: combo), command.outsideText, shell.stripInFront
            else { return false }
            shell.run(command)
            return true
        }
    }
}

/// Where a window is picked up: a tab, or (with `option`) anywhere on a window. SwiftUI's drag gesture is not enough here:
/// in the title-bar band, where the tabs sit, macOS takes a mouse drag to move the window before SwiftUI sees it. This
/// view opts out of that (`mouseDownCanMoveWindow`) and tracks the mouse itself. Points are in the window's content,
/// top-left origin, which is the strip's coordinate space.
struct DragHandle: NSViewRepresentable {
    var option = false
    /// Shows the grab hand: open over the handle, closed while dragging.
    var grab = false
    let changed: (_ translation: CGSize, _ location: CGPoint) -> Void
    let ended: () -> Void
    var tapped: (() -> Void)? = nil
    var doubleTapped: (() -> Void)? = nil

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) {
        view.option = option
        if view.grab != grab {
            view.grab = grab
            view.window?.invalidateCursorRects(for: view)
        }
        view.changed = changed
        view.ended = ended
        view.tapped = tapped
        view.doubleTapped = doubleTapped
    }

    final class HandleView: NSView {
        var option = false
        var grab = false
        var changed: (CGSize, CGPoint) -> Void = { _, _ in }
        var ended: () -> Void = {}
        var tapped: (() -> Void)?
        var doubleTapped: (() -> Void)?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { if grab { addCursorRect(bounds, cursor: .openHand) } }

        /// Without `option` held an option handle lets the click through to the window under it.
        override func hitTest(_ point: NSPoint) -> NSView? {
            if option, NSApp.currentEvent?.modifierFlags.contains(.option) != true { return nil }
            return super.hitTest(point)
        }

        /// The press hands the rest of the drag to a `DragTracker`: SwiftUI may rebuild this view while the window it
        /// sits on moves, and a rebuilt view no longer gets the drag's events.
        override func mouseDown(with event: NSEvent) {
            guard let height = window?.contentView?.bounds.height else { return }
            if event.clickCount == 2, let doubleTapped { return doubleTapped() }
            if grab { NSCursor.closedHand.set() }
            let (grab, ended, tapped) = (grab, ended, tapped)
            DragTracker.start(at: event, height: height, changed: changed) { [weak self] moved in
                if grab, let self { self.window?.invalidateCursorRects(for: self) }
                if moved { ended() } else { tapped?() }
            }
        }
    }
}

/// One drag, from a press to its release, followed with a local event monitor so it survives its handle view.
/// Points are in the window's content, top-left origin. A drag whose release never arrives (the app switched away
/// mid-drag) ends when the app goes to the background, or at the next event with the button up.
@MainActor private final class DragTracker {
    private static var current: DragTracker?
    private let start: CGPoint
    private let height: CGFloat
    private let changed: (CGSize, CGPoint) -> Void
    private let finished: (_ moved: Bool) -> Void
    private var moved = false
    private var monitor: Any?
    private var resign: NSObjectProtocol?

    private init(
        start: CGPoint, height: CGFloat, changed: @escaping (CGSize, CGPoint) -> Void,
        finished: @escaping (Bool) -> Void
    ) {
        self.start = start
        self.height = height
        self.changed = changed
        self.finished = finished
    }

    static func start(
        at event: NSEvent, height: CGFloat, changed: @escaping (CGSize, CGPoint) -> Void,
        finished: @escaping (Bool) -> Void
    ) {
        current?.stop()
        let p = event.locationInWindow
        let tracker = DragTracker(
            start: CGPoint(x: p.x, y: height - p.y), height: height, changed: changed, finished: finished)
        tracker.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { event in
            MainActor.assumeIsolated { tracker.handle(event) }
            return nil
        }
        tracker.resign = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { tracker.end() }
        }
        current = tracker
    }

    private func handle(_ event: NSEvent) {
        let p = event.locationInWindow
        let now = CGPoint(x: p.x, y: height - p.y)
        if event.type == .leftMouseUp || NSEvent.pressedMouseButtons & 1 == 0 {
            end()
            return
        }
        let delta = CGSize(width: now.x - start.x, height: now.y - start.y)
        if !moved, hypot(delta.width, delta.height) < 4 { return }
        moved = true
        changed(delta, now)
    }

    /// The drag is over: the window lands, or the press was a click.
    private func end() {
        guard monitor != nil else { return }
        stop()
        finished(moved)
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resign { NotificationCenter.default.removeObserver(resign) }
        resign = nil
        if Self.current === self { Self.current = nil }
    }
}
