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
    /// Typed or pasted bytes, and the emulator's answers to what the output asks. Never called for history.
    var onInput: ((Data) -> Void)? { get set }
    /// The screen now fits this many columns and rows (only while it fills its well).
    var onFit: ((_ cols: Int, _ rows: Int) -> Void)? { get set }
    var onBell: (() -> Void)? { get set }
    var isLaidOut: Bool { get }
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
    var onInput: ((Data) -> Void)?
    var onFit: ((Int, Int) -> Void)?
    var onBell: (() -> Void)?
    var isLaidOut: Bool { view.bounds.width > 0 }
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
struct TerminalScreen: NSViewRepresentable {
    let engine: any TerminalEngine
    let style: TerminalStyle

    func makeNSView(context: Context) -> NSView {
        engine.apply(style)
        return engine.view
    }

    func updateNSView(_ view: NSView, context: Context) { engine.apply(style) }
}
