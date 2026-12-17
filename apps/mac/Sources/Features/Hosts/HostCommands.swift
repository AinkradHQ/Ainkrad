import SwiftUI

/// The menu bar's Host menu as the App passes it in: SwiftUI menus update only from what the App gives them.
struct HostMenuState: Equatable {
    /// Hosts is in front: its items act, and File's ⌘N item adds a host.
    let inFront: Bool
    /// A host the items act on: the open page, the quick view, or the selected tile.
    let host: String?

    @MainActor init(_ model: HostsModel, inFront: Bool) {
        self.inFront = inFront
        host = inFront && model.terminals.openID == nil ? (model.pageID ?? model.quickID ?? model.selection) : nil
    }
}

/// The Host menu: every action on a host. Return, ⌘↓ and ⌘⌫ stay off it as shortcuts (they move or delete in text
/// fields); the shelf's key hints and the items' help name them.
struct HostCommands: Commands {
    let hosts: HostsModel
    let state: HostMenuState

    var body: some Commands {
        CommandMenu("Host") {
            Button("Connect") { hosts.connect() }.disabled(state.host == nil)
            Button("Open Page") { hosts.openPage() }.disabled(state.host == nil)
            Button("Copy SSH Command") { if let id = state.host { hosts.copyCommand(id) } }.disabled(state.host == nil)
            Divider()
            Button("Edit Host…") { hosts.edit() }.keyboardShortcut(HostKey.edit.shortcut).disabled(state.host == nil)
            Button("Duplicate") { if let id = state.host { hosts.duplicate(id) } }.disabled(state.host == nil)
            Button("Delete") { hosts.delete() }.disabled(state.host == nil)
            Divider()
            Button("Import from ~/.ssh/config…") { hosts.startImport() }.disabled(!state.inFront)
            Button("Keys…") { hosts.keysShown = true }.disabled(!state.inFront)
        }
    }
}
