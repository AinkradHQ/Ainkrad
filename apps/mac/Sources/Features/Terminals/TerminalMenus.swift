import AinkradUI
import SwiftUI

/// The glass menus of a terminal: a row's right-click, the header's •••, the Running command menu and the switcher.
@MainActor
enum TerminalMenus {
    /// A row's right-click, in the list or the rail. From the rail (a terminal already open) Open and Rename show it in
    /// place, as a click does: Settings' Start in Focus and Hide the rail apply only when opening from the list.
    static func row(_ t: TerminalItem, model: TerminalsModel) -> [CoreDropdownItem] {
        let done = t.state.isEnded
        let onScreen = t.id == model.openID || t.id == model.splitID
        func show() { if model.openID == nil { model.open(t.id) } else { model.show(t.id) } }
        return [
            CoreDropdownItem("Open", symbol: "arrow.up.right") { show() },
            CoreDropdownItem("Rename…", symbol: "pencil") {
                if model.openID == nil { model.open(t.id, fromList: false) } else { model.show(t.id) }
                model.renaming = t.id
            },
        ]
            // Only once the machine reported the folder (as •••), so it never does nothing.
            + (t.path != nil
                ? [CoreDropdownItem("Copy Folder Path", symbol: "doc.on.doc") { model.copyFolderPath(t.id) }] : [])
            // An idle one only: on screen, it is already in use.
            + (t.closesAt != nil && !done && !onScreen
                ? [CoreDropdownItem("Keep Open", symbol: "clock") { model.keepOpen(t.id) }] : [])
            + [
                done
                    ? CoreDropdownItem("Close", symbol: "xmark") { model.remove(t.id, undo: true) }
                    : CoreDropdownItem("End…", symbol: "trash", destructive: true, note: TerminalKey.end.keys) {
                        model.askEnd(t.id)
                    }
            ]
    }

    /// The header's •••.
    static func more(_ t: TerminalItem, model: TerminalsModel) -> [CoreDropdownItem] {
        let done = !t.state.isRunning
        var items = [
            CoreDropdownItem("Rename…", symbol: "pencil") { model.renaming = t.id },
            CoreDropdownItem(
                model.focusTitle, symbol: "arrow.up.left.and.arrow.down.right", note: TerminalKey.focus.keys
            ) { model.toggleFocus() },
        ]
        // At 640 there is no rail to hide (Focus still offers it back).
        if !model.narrow || model.focus {
            items.append(
                CoreDropdownItem(model.sidebarTitle, symbol: "sidebar.left", note: TerminalKey.sidebar.keys) {
                    model.toggleRail()
                })
        }
        if !done {
            items.append(
                CoreDropdownItem(
                    model.splitTitle, symbol: "rectangle.split.2x1", enabled: !model.narrow,
                    note: model.narrow ? "Window too narrow" : TerminalKey.split.keys
                ) { model.toggleSplit() })
        }
        if t.path != nil {
            items.append(CoreDropdownItem("Copy Folder Path", symbol: "doc.on.doc") { model.copyFolderPath(t.id) })
        }
        if t.state.isEnded {
            items.append(
                CoreDropdownItem("Restart in Same Folder", symbol: "arrow.clockwise") { model.restart(t.id) })
            items.append(CoreDropdownItem("Close", symbol: "xmark") { model.remove(t.id, undo: true) })
        } else {
            items.append(
                CoreDropdownItem("Detach", symbol: "eject", note: ShellShortcut.closeWindow.keys) { model.detach(t.id) }
            )
            items.append(
                CoreDropdownItem("End…", symbol: "trash", destructive: true, note: TerminalKey.end.keys) {
                    model.askEnd(t.id)
                })
        }
        return items
    }

    /// Running command…: signals to whatever runs in the foreground.
    static func command(_ t: TerminalItem, model: TerminalsModel) -> [CoreDropdownItem] {
        let paused = model.isPaused(t.id)
        return [
            CoreDropdownItem(TerminalSignal.stop.title, symbol: TerminalSignal.stop.symbol, note: "Like ⌃C") {
                model.signal(t.id, .stop)
            },
            paused
                ? CoreDropdownItem(TerminalSignal.resume.title, symbol: TerminalSignal.resume.symbol) {
                    model.signal(t.id, .resume)
                }
                : CoreDropdownItem(TerminalSignal.pause.title, symbol: TerminalSignal.pause.symbol, note: "Like ⌃Z") {
                    model.signal(t.id, .pause)
                },
            CoreDropdownItem(
                TerminalSignal.forceQuit.title, symbol: TerminalSignal.forceQuit.symbol, destructive: true,
                note: "No cleanup"
            ) { model.signal(t.id, .forceQuit) },
        ]
    }

    /// At 640 the rail folds into this switcher in the header.
    static func switcher(model: TerminalsModel) -> [CoreDropdownItem] {
        model.order.enumerated().map { n, t in
            let machine = model.machine(t.machineID)?.name ?? ""
            return CoreDropdownItem(
                t.title, id: t.id, symbol: Route.terminals.symbol, checked: t.id == model.current?.id,
                note: n < 9 ? "⌘\(n + 1)" : machine
            ) { model.show(t.id) }
        }
    }
}

/// The menu bar's Terminal menu as the App passes it in: SwiftUI menus update only from what the App gives them.
struct TerminalMenuState: Equatable {
    /// Terminals is in front with a terminal open: the menu acts, and ⌘W detaches.
    let open: Bool
    let splitTitle: String
    let focusTitle: String
    /// Closing a split always works; a new one needs a running terminal and room for two.
    let splitEnabled: Bool

    @MainActor init(_ model: TerminalsModel, open: Bool) {
        self.open = open
        // A menu bar item has no note: its title says why it is off.
        splitTitle = model.splitOffReason.map { "\(model.splitTitle) (\($0))" } ?? model.splitTitle
        focusTitle = model.focusTitle
        splitEnabled = open && (model.splitID != nil || model.canSplit)
    }
}

/// Terminals' own keys (the ones Settings can't rebind), in one table: the binding and the text shown for it.
enum TerminalKey {
    case find, back, sidebar, focus, split, end, next, previous

    var combo: KeyCombo {
        switch self {
        case .find: KeyCombo("f", [.command, .option])
        case .back: KeyCombo("[")
        case .sidebar: KeyCombo("s", [.command, .control])
        case .focus: KeyCombo("f", [.command, .shift])
        case .split: KeyCombo("d")
        case .end: KeyCombo("delete")
        case .next: KeyCombo("tab", .control)
        case .previous: KeyCombo("tab", [.control, .shift])
        }
    }

    var shortcut: KeyboardShortcut { combo.shortcut }
    /// "⇧⌘F".
    var keys: String { combo.display }
    /// " (⇧⌘F)", for a help text.
    var help: String { " (\(keys))" }
}

extension TerminalsModel {
    /// Why Split in Two is off, for the menu bar; nil when it is on, or when a split is there to close.
    fileprivate var splitOffReason: String? {
        guard splitID == nil else { return nil }
        guard let state = item(openID)?.state else { return "No Terminal Open" }
        if narrow { return "Window Too Narrow" }
        if state.isEnded { return "Terminal Ended" }
        return state.isRunning ? nil : "Machine Offline"
    }

    // The titles of the toggles, wherever they show (the header's •••, its icons' help, the menu bar).
    var splitTitle: String { splitID == nil ? "Split in Two" : "Close the Split" }
    var focusTitle: String { focus ? "Leave Focus" : "Enter Focus" }
    var sidebarTitle: String { railHidden || focus ? "Show Sidebar" : "Hide Sidebar" }
}

/// A rebindable shortcut in a help text: " (⌘T)", or nothing when the person removed it.
@MainActor
enum Keys {
    static func of(_ command: ShellShortcut) -> String { command.keys.isEmpty ? "" : " (\(command.keys))" }
}
