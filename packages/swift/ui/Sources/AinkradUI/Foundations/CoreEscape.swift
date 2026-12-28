import SwiftUI

#if os(macOS)
import AppKit
#endif

/// The one Esc owner. Anything that closes on Esc (dropdowns, confirm cards, the launcher, overlays, dialogs) registers a closer
/// while it is up; one local key monitor hands Esc to the newest closer first. A closer returns false when it has nothing to
/// close, and the next one down is asked; when none handles it the key travels on to the pane's own `onKeyPress` back handler.
/// A closer belongs to the window that was key when it registered: Esc in another window never reaches it.
@MainActor
public final class CoreEscape {
    public static let shared = CoreEscape()
    public typealias Closer = @MainActor () -> Bool

    private var stack: [(id: Int, window: Int?, close: Closer)] = []
    private var next = 0
    private var monitor: Any?
    #if os(macOS)
    /// The Esc being handled, for a closer that passes it on (a modal hands it to its own Cancel button); nil otherwise.
    public private(set) var event: NSEvent?
    #endif

    public init() {}

    /// Registers a closer on top of the stack and returns the id to `remove` it with.
    @discardableResult
    public func push(_ close: @escaping Closer) -> Int {
        // ponytail: the key window at registration stands for the view's window; things that close on Esc appear where
        // the person is working. Resolve the real window (an NSViewRepresentable) if a background window ever registers.
        push(close, window: Self.keyWindow)
    }

    /// Registers a closer for `window` (a window number; nil: Esc in any window reaches it).
    @discardableResult
    public func push(_ close: @escaping Closer, window: Int?) -> Int {
        next += 1
        stack.append((next, window, close))
        install()
        return next
    }

    public func remove(_ id: Int) { stack.removeAll { $0.id == id } }

    /// Asks the closers of `window` newest first (nil: every closer). True when one of them handled the key.
    @discardableResult
    public func handle(in window: Int? = nil) -> Bool {
        for entry in stack.reversed() where window == nil || entry.window == nil || entry.window == window {
            if entry.close() { return true }
        }
        return false
    }

    private static var keyWindow: Int? {
        #if os(macOS)
        NSApp?.keyWindow?.windowNumber
        #else
        nil
        #endif
    }

    #if os(macOS)
    /// A text editor has the keyboard: a field, a text view, or a web page (all take text through the input method).
    public static func isTextEditor(_ responder: NSResponder?) -> Bool { responder is any NSTextInputClient }

    /// An input method is composing in it (Japanese, Chinese): Esc is the composition's until it is done.
    static func composing(_ responder: NSResponder?) -> Bool {
        (responder as? any NSTextInputClient)?.hasMarkedText() ?? false
    }
    #endif

    private func install() {
        #if os(macOS)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [self] e in
            guard e.keyCode == KeyCode.escape.rawValue,
                e.modifierFlags.intersection([.command, .option, .control]).isEmpty
            else { return e }
            if Self.composing(e.window?.firstResponder) { return e }
            let window = e.window?.windowNumber
            return MainActor.assumeIsolated {
                event = e
                defer { event = nil }
                return handle(in: window)
            } ? nil : e
        }
        #endif
    }
}

private struct EscapeCloser: ViewModifier {
    let active: Bool
    let close: CoreEscape.Closer
    @State private var id: Int?

    func body(content: Content) -> some View {
        content
            .onAppear { sync() }
            .onDisappear { drop() }
            .onChange(of: active) { sync() }
    }

    private func sync() {
        if active, id == nil { id = CoreEscape.shared.push(close) } else if !active { drop() }
    }

    private func drop() {
        if let id { CoreEscape.shared.remove(id) }
        id = nil
    }
}

extension View {
    /// Esc runs `close` while this view is on screen (and `active`), above everything registered before it.
    public func coreEscape(active: Bool = true, _ close: @escaping CoreEscape.Closer) -> some View {
        modifier(EscapeCloser(active: active, close: close))
    }
}
