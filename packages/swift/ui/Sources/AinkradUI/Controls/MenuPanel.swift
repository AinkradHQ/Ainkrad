import SwiftUI

#if os(macOS)
import AppKit
#endif

/// What `CoreDropdown` and `corePopover` share: the panel's glass frame and shadow, the window frames they track, and the
/// click-outside monitor that closes them. One copy, so a menu and a popover always look and close the same.
extension View {
    /// The floating panel's frame: the menu radius, the glass rim and its shadow.
    func coreMenuPanel() -> some View {
        coreFrame(radius: Radius.cardMac + Space.s1)
            .shadow(color: GlassInk.shade(0.3), radius: Space.s6, y: Space.s2)
    }

    /// Keeps `frame` at this view's frame in window coordinates while `active`, for the click-outside test. Only
    /// while it is needed: every dropdown wrote its frame on every frame of the strip's glide, re-running hundreds of
    /// bodies per frame while apps switched (2026-12-21).
    func coreWindowFrame(_ frame: Binding<CGRect>, active: Bool = true) -> some View {
        background {
            if active {
                GeometryReader { g in
                    Color.clear.onChange(of: g.frame(in: .global), initial: true) { _, f in frame.wrappedValue = f }
                }
            }
        }
    }
}

/// A click outside both the trigger and the panel closes it and still reaches what was clicked; scrolling outside the
/// panel closes it, as a Mac menu does (the trigger may be leaving the screen), while scrolling inside scrolls it.
/// Anything in another window closes it too: the frames are this window's coordinates. SwiftUI has no click-outside,
/// so this stays an event monitor; the owner removes it with `stop` when the panel closes or the view goes away.
@MainActor
enum OutsideClicks {
    static func watch(trigger: @escaping () -> CGRect, panel: @escaping () -> CGRect, close: @escaping () -> Void)
        -> Any?
    {
        #if os(macOS)
        let home = NSApp.keyWindow?.windowNumber
        return NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { e in
            guard e.window?.windowNumber == home else {
                close()
                return e
            }
            let height = e.window?.contentView?.bounds.height ?? 0
            let p = CGPoint(x: e.locationInWindow.x, y: height - e.locationInWindow.y)
            let inside = panel().contains(p) || (e.type != .scrollWheel && trigger().contains(p))
            if !inside { close() }
            return e
        }
        #else
        return nil
        #endif
    }

    static func stop(_ monitor: Any?) {
        #if os(macOS)
        if let monitor { NSEvent.removeMonitor(monitor) }
        #endif
    }
}
