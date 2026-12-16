import AinkradUI
import Foundation

/// The glass menus of a terminal: a row's right-click, the header's •••, the Running command menu and the switcher.
@MainActor
enum TerminalMenus {
    static func row(_ t: TerminalItem, model: TerminalsModel) -> [CoreDropdownItem] {
        let done = t.state.isEnded
        return [
            CoreDropdownItem("Open", symbol: "arrow.up.right") { model.open(t.id) },
            CoreDropdownItem("Rename…", symbol: "pencil") {
                model.open(t.id, fromList: false)
                model.renaming = t.id
            },
            CoreDropdownItem("Copy Folder Path", symbol: "doc.on.doc") { model.copyFolderPath(t.id) },
        ]
            + (t.closesAt != nil && !done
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
            CoreDropdownItem(
                model.railHidden || model.focus ? "Show Sidebar" : "Hide Sidebar", symbol: "sidebar.left", note: "⌃⌘S"
            ) { model.toggleRail() },
        ]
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

/// A rebindable shortcut in a help text: " (⌘T)", or nothing when the person removed it.
@MainActor
enum Keys {
    static func of(_ command: ShellShortcut) -> String { command.keys.isEmpty ? "" : " (\(command.keys))" }
}
