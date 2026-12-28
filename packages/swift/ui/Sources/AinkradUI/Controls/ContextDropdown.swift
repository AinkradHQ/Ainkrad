import SwiftUI

#if os(macOS)
import AppKit

extension View {
    /// A right-click menu drawn as the glass dropdown (Ahmed, 2026-12-02: "same as the ••• menu"), opening at the
    /// view's trailing edge. Left clicks still reach the view.
    public func coreContextMenu(_ items: @escaping () -> [CoreDropdownItem]) -> some View {
        modifier(ContextDropdown(items: items))
    }
}

private struct ContextDropdown: ViewModifier {
    let items: () -> [CoreDropdownItem]
    @State private var open = false
    @State private var frame = CGRect.zero
    @State private var monitor: Any?
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            // The frame only while the pointer is over the view (when a right click can come): every row wrote it on
            // every frame of the strip's glide otherwise.
            .coreWindowFrame($frame, active: hovering)
            .overlay(alignment: .bottomTrailing) {
                CoreDropdown(items: open ? items() : [], isPresented: $open) { Color.clear.frame(width: 1, height: 1) }
                    .allowsHitTesting(open)
                    .accessibilityHidden(true)
            }
            // VoiceOver and other assistive tools open the same menu without a mouse.
            .accessibilityAction(named: "Show Menu") { open = true }
            // Watch right clicks only while the pointer is over the view, so a long list keeps no monitors.
            .onHover { inside in
                hovering = inside
                inside ? watch() : stop()
            }
            .onDisappear { stop() }
    }

    private func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
            guard let height = event.window?.contentView?.bounds.height else { return event }
            let point = CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)
            guard frame.contains(point) else { return event }
            open = true
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
#endif
