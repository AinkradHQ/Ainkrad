import AppKit
import SwiftTerm

extension ShellModel {
    /// This window's keys may answer a request: it takes keys, and no menu or overview lies over it.
    func answersKeys(_ window: AppWindow) -> Bool { takesKeys(window) && uncovered }

    /// The same for a screen with one window.
    func answersKeys(_ screen: Route) -> Bool { takesKeys(screen) && uncovered }

    private var uncovered: Bool { openMenu == nil && !strip.overview }
}

extension NSWindow {
    /// The cursor is in a text box or a terminal: keys there are typing, never the screen's.
    var isTyping: Bool { firstResponder is NSText || firstResponder is TerminalView }
}
