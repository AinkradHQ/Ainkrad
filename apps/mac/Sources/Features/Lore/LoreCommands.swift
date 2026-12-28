import SwiftUI

/// The menu bar's Note menu as the App passes it in: SwiftUI menus update only from what the App gives them.
struct LoreMenuState: Equatable {
    /// Lore is in front: its items act, File's ⌘N item makes a note, and its keys win over the same keys elsewhere.
    let inFront: Bool
    /// A note is on the page.
    let note: Bool
    let drawerPinned: Bool

    @MainActor init(_ model: LoreModel, inFront: Bool) {
        self.inFront = inFront
        note = inFront && model.place == .page && model.currentID != nil
        drawerPinned = model.drawerPinned
    }
}

/// The Note menu: Lore's keys, so they can be found. ⌘⌫ stays off it (it deletes in the text); the shortcut sheet
/// (⌘/) and the drawer's menu name it.
struct LoreCommands: Commands {
    let lore: LoreModel
    let state: LoreMenuState

    /// Lore's keys exist only while Lore is in front (⌥⌘T is New Terminal… and ⌥⌘H Hide Others elsewhere).
    private func key(_ key: LoreKey) -> KeyboardShortcut? { state.inFront ? key.shortcut : nil }

    var body: some Commands {
        CommandMenu("Note") {
            Button("Today’s Note") { lore.openToday() }.keyboardShortcut(key(.today))
                .disabled(!state.inFront)
            Button("Go to a Note or Search…") { lore.openPalette() }.disabled(!state.inFront)
            Button("All Notes") { lore.showAll(.all) }.disabled(!state.inFront)
            Button("Search All Notes") { lore.showAll() }.keyboardShortcut(key(.findAll))
                .disabled(!state.inFront)
            Divider()
            Button(state.drawerPinned ? "Unpin the Drawer" : "Show or Hide the Drawer") {
                state.drawerPinned ? lore.togglePin() : lore.toggleDrawer()
            }
            .keyboardShortcut(key(.drawer)).disabled(!state.inFront)
            Button("Back") { lore.goBack() }.keyboardShortcut(key(.back))
                .disabled(!state.inFront || !lore.canGoBack)
            Button("Forward") { lore.goForward() }.keyboardShortcut(key(.forward))
                .disabled(!state.inFront || !lore.canGoForward)
            Divider()
            Button("Outline") { lore.toggle(.outline) }.disabled(!state.note)
            Button("Linked Notes") { lore.toggle(.linked) }.keyboardShortcut(key(.linked))
                .disabled(!state.note)
            Button("History") { lore.toggle(.history) }.keyboardShortcut(key(.history))
                .disabled(!state.note)
            Divider()
            Button("Move to Trash") { lore.trashNote() }.disabled(!state.note)
            Button("Edit Templates…") { lore.editTemplates() }.disabled(!state.inFront)
        }
    }
}

extension LoreModel {
    /// The shell's keys and launcher rows that reach Lore (it is in front by then).
    func run(_ action: ShellAction.Lore) {
        switch action {
        case .newNote: newNote()
        case .today: openToday()
        case .allNotes: showAll(.all)
        case .palette:
            if paletteQuery == nil { openPalette() } else { paletteQuery = nil }
        case .shortcuts: sheet = .shortcuts
        case .search(let words):
            openPalette()
            searchPalette(words)
        }
    }
}
