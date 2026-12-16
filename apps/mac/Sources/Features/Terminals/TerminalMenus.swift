import AinkradUI
import Foundation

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
                    : CoreDropdownItem("End…", symbol: "trash", destructive: true, note: "⌘⌫") { model.askEnd(t.id) }
            ]
    }

    /// The header's •••.
    static func more(_ t: TerminalItem, model: TerminalsModel) -> [CoreDropdownItem] {
        let done = !t.state.isRunning
        var items = [
            CoreDropdownItem("Rename…", symbol: "pencil") { model.renaming = t.id },
            CoreDropdownItem(
                model.focus ? "Leave Focus" : "Enter Focus", symbol: "arrow.up.left.and.arrow.down.right", note: "⇧⌘F"
            ) { model.toggleFocus() },
        ]
        // At 640 there is no rail to hide (Focus still offers it back).
        if !model.narrow || model.focus {
            items.append(
                CoreDropdownItem(
                    model.railHidden || model.focus ? "Show Sidebar" : "Hide Sidebar", symbol: "sidebar.left",
                    note: "⌃⌘S"
                ) { model.toggleRail() })
        }
        if !done, !model.narrow {
            items.append(
                CoreDropdownItem(
                    model.splitID == nil ? "Split in Two" : "Close the Split", symbol: "rectangle.split.2x1",
                    note: "⌘D"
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
            items.append(CoreDropdownItem("Detach", symbol: "eject", note: "⌘W") { model.detach(t.id) })
            items.append(
                CoreDropdownItem("End…", symbol: "trash", destructive: true, note: "⌘⌫") { model.askEnd(t.id) })
        }
        return items
    }

    /// Running command…: signals to whatever runs in the foreground.
    static func command(_ t: TerminalItem, model: TerminalsModel) -> [CoreDropdownItem] {
        let paused = model.isPaused(t.id)
        return [
            CoreDropdownItem("Stop", symbol: TerminalSignal.stop.symbol, note: "Like ⌃C") { model.signal(t.id, .stop) },
            paused
                ? CoreDropdownItem("Resume", symbol: TerminalSignal.resume.symbol) { model.signal(t.id, .resume) }
                : CoreDropdownItem("Pause", symbol: TerminalSignal.pause.symbol, note: "Like ⌃Z") {
                    model.signal(t.id, .pause)
                },
            CoreDropdownItem(
                "Force Quit", symbol: TerminalSignal.forceQuit.symbol, destructive: true, note: "No cleanup"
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
    var open = false
    var split = false
    var focus = false
    var canSplit = false

    @MainActor init(_ model: TerminalsModel, open: Bool) {
        self.open = open
        split = model.splitID != nil
        focus = model.focus
        canSplit = model.canSplit
    }

    var splitTitle: String { split ? "Close the Split" : "Split in Two" }
    /// Closing a split always works; a new one needs a running terminal and room for two.
    var splitEnabled: Bool { open && (split || canSplit) }
    var focusTitle: String { focus ? "Leave Focus" : "Focus" }
}

/// A rebindable shortcut in a help text: " (⌘T)", or nothing when the person removed it.
@MainActor
enum Keys {
    static func of(_ command: ShellShortcut) -> String { command.keys.isEmpty ? "" : " (\(command.keys))" }
}
