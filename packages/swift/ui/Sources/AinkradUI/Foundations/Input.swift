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

extension EventModifiers {
    /// The modifiers a person holds (⌘ ⇧ ⌥ ⌃), without the flags the system adds itself: an arrow key's press carries
    /// `.numericPad` and `.function`, and Caps Lock adds `.capsLock`. Compare `press.modifiers.held`, never
    /// `press.modifiers`, or a plain arrow never reads as plain.
    public var held: EventModifiers { intersection([.command, .shift, .option, .control]) }
}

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
    /// Never removed: the one instance lives as long as the app.
    @ObservationIgnored private var monitor: Any?

    private init() {
        #if os(macOS)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
            [weak self] e in
            let key = e.type == .keyDown
            let navigation = key && KeyCode(rawValue: e.keyCode).map(Self.navigationKeys.contains) == true
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Self.navigating(
                    after: key ? (navigation ? .navigationKey : .otherKey) : .click, was: self.navigating)
                if now != self.navigating { self.navigating = now }
            }
            return e
        }
        #endif
    }

    /// Whether a control with keyboard focus should look focused. In a ButtonStyle, `isFocused` reports the nearest
    /// focusable *ancestor*, so a click that focused a card or pane lit every button inside it (Ahmed, 2026-11-16, twice).
    /// The focus look shows only while the keyboard is navigating: Tab or an arrow turns it on, any click turns it off.
    public static func showsFocus(_ focused: Bool) -> Bool { focused && shared.navigating }

    enum Event { case navigationKey, otherKey, click }

    /// A navigation key turns the focus look on, a click turns it off, any other key leaves it as it was.
    nonisolated static func navigating(after event: Event, was: Bool) -> Bool {
        switch event {
        case .navigationKey: true
        case .click: false
        case .otherKey: was
        }
    }

    #if os(macOS)
    /// Tab, Space and the four arrows: the keys that move or use keyboard focus.
    static let navigationKeys: Set<KeyCode> = [.tab, .space, .left, .right, .down, .up]
    #endif
}

extension View {
    /// ← and → as "previous" and "next". In a right-to-left layout the right arrow goes back, so the steps swap.
    public func coreSideKeys(_ step: @escaping (Int) -> KeyPress.Result) -> some View { modifier(SideKeys(step: step)) }
}

private struct SideKeys: ViewModifier {
    let step: (Int) -> KeyPress.Result
    @Environment(\.layoutDirection) private var direction
    func body(content: Content) -> some View {
        let flip = direction == .rightToLeft ? -1 : 1
        content
            .onKeyPress(.leftArrow) { step(-flip) }
            .onKeyPress(.rightArrow) { step(flip) }
    }
}

/// The two arrow keys as a hint reads them: "← →" on a left-to-right line, reversed in the text so they still sit in
/// keyboard order on a right-to-left line.
public func coreArrowKeys() -> String {
    Locale.current.language.characterDirection == .rightToLeft ? "→ ←" : "← →"
}
