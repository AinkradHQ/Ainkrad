import AppKit
import SwiftUI

/// How a screen lays its terminal out: filling its well, or at another device's size inside it.
enum TerminalLayoutMode: Equatable {
    case fill
    case letterbox(cols: Int, rows: Int)
}

/// The terminal emulator behind a screen: the one seam between Terminals and the engine (SwiftTerm, `TerminalSurface`).
/// `TerminalLink` drives it; tests drive a scripted one.
@MainActor
protocol TerminalEngine: AnyObject {
    /// What the well hosts.
    var view: NSView { get }
    /// Bytes for the shell, never for history: `typed` is a person's (keys, paste, a drop, the mouse); otherwise it's
    /// the emulator answering what live output asked (a device query), which must not take the size.
    var onInput: ((_ bytes: Data, _ typed: Bool) -> Void)? { get set }
    /// The screen now fits this many columns and rows (only while it fills its well).
    var onFit: ((_ cols: Int, _ rows: Int) -> Void)? { get set }
    var onBell: (() -> Void)? { get set }
    /// ⌘⌫ while the terminal itself has the keys: End… (a shell never gets ⌘ keys).
    var onEnd: (() -> Void)? { get set }
    var isLaidOut: Bool { get }
    /// The screen sits in a window at a real size (not zero, not mid-creation, not hidden): only then is `size` one to
    /// send Core. SwiftTerm clamps any narrower frame to 2 columns, and a shell redrawn at that width stays wrapped.
    var hasRealFrame: Bool { get }
    var size: (cols: Int, rows: Int) { get }
    var isFocused: Bool { get }
    /// A full-screen program (htop, vim) is on the alternate screen: it needs Esc.
    var fullScreenProgram: Bool { get }
    func apply(_ style: TerminalStyle)
    /// Draws `data`. `history` is output written before this attach: drawn without answering what it asks.
    func feed(_ data: Data, history: Bool)
    /// Clears the screen and scrollback.
    func reset()
    func layoutMode(_ mode: TerminalLayoutMode)
    /// Lays out now, so `size` is the well's.
    func layoutNow()
    func focus()
    /// The screen is going away: stop watching the keys.
    func stop()
}

extension TerminalEngine {
    func stop() {}
}

enum TerminalEngines {
    /// The engine this build has.
    @MainActor static func make() -> any TerminalEngine {
        #if canImport(SwiftTerm)
        TerminalSurface()
        #else
        NoEngine()
        #endif
    }
}

/// Stands in while the build has no emulator linked: a blank well that draws nothing and sends nothing.
@MainActor
final class NoEngine: TerminalEngine {
    let view = NSView()
    var onInput: ((Data, Bool) -> Void)?
    var onFit: ((Int, Int) -> Void)?
    var onBell: (() -> Void)?
    var onEnd: (() -> Void)?
    var isLaidOut: Bool { view.bounds.width > 0 }
    var hasRealFrame: Bool { false }
    var size: (cols: Int, rows: Int) { (0, 0) }
    var isFocused: Bool { false }
    var fullScreenProgram: Bool { false }
    func apply(_ style: TerminalStyle) {}
    func feed(_ data: Data, history: Bool) {}
    func reset() {}
    func layoutMode(_ mode: TerminalLayoutMode) {}
    func layoutNow() {}
    func focus() {}
}

/// One terminal's screen in SwiftUI. The style comes from Settings; the engine is owned by its `TerminalLink`.
/// SwiftUI gets a holder of its own each time it makes this view, and the engine's view moves into the newest holder:
/// handing it the engine's view itself let a rebuilt screen's old host take that view away from the new one, which then
/// showed nothing.
struct TerminalScreen: NSViewRepresentable {
    let engine: any TerminalEngine
    let style: TerminalStyle

    func makeNSView(context: Context) -> NSView {
        engine.apply(style)
        let holder = NSView()
        adopt(into: holder)
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
        engine.apply(style)
        if engine.view.superview !== holder { adopt(into: holder) }
    }

    static func dismantleNSView(_ holder: NSView, coordinator: ()) {
        // Only what it still holds: the engine's view may have moved to a newer holder.
        for view in holder.subviews { view.removeFromSuperview() }
    }

    /// The holder shows exactly one screen, this engine's: another terminal's view that was here goes.
    private func adopt(into holder: NSView) {
        let view = engine.view
        for other in holder.subviews where other !== view { other.removeFromSuperview() }
        view.removeFromSuperview()
        view.frame = holder.bounds
        view.autoresizingMask = [.width, .height]
        holder.addSubview(view)
    }
}
