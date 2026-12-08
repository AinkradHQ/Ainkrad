import SwiftUI

#if os(macOS)
import AppKit

/// The Mac's virtual key codes the NSEvent monitors listen for.
enum KeyCode: UInt16 {
    case tab = 48
    case space = 49
    case escape = 53
    case left = 123
    case right = 124
    case down = 125
    case up = 126
}
#endif

extension KeyEquivalent {
    /// The keypad's Enter, which `onKeyPress` reports apart from Return.
    static let keypadEnter = KeyEquivalent("\u{3}")
}

/// How the person is moving around right now: with the keyboard (Tab, arrows) or the pointer. Observed, so focus looks
/// redraw the moment it changes.
@MainActor @Observable
public final class CoreInputMode {
    public static let shared = CoreInputMode()
    public private(set) var navigating = false
    @ObservationIgnored private var monitor: Any?

    private init() {
        #if os(macOS)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
            [weak self] e in
            let key = e.type == .keyDown
            let navigation = key && KeyCode(rawValue: e.keyCode).map(Self.navigationKeys.contains) == true
            MainActor.assumeIsolated {
                guard let self else { return }
                // A navigation key turns the focus look on, a click turns it off, any other key leaves it.
                let now = navigation || (key && self.navigating)
                if now != self.navigating { self.navigating = now }
            }
            return e
        }
        #endif
    }

    isolated deinit {
        #if os(macOS)
        if let monitor { NSEvent.removeMonitor(monitor) }
        #endif
    }

    /// Whether a control with keyboard focus should look focused. In a ButtonStyle, `isFocused` reports the nearest
    /// focusable *ancestor*, so a click that focused a card or pane lit every button inside it (Ahmed, 2026-11-16, twice).
    /// The focus look shows only while the keyboard is navigating: Tab or an arrow turns it on, any click turns it off.
    public static func showsFocus(_ focused: Bool) -> Bool { focused && shared.navigating }

    #if os(macOS)
    /// Tab, Space and the four arrows: the keys that move or use keyboard focus.
    static let navigationKeys: Set<KeyCode> = [.tab, .space, .left, .right, .down, .up]
    #endif
}
