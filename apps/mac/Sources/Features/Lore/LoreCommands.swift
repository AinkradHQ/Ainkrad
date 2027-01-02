import SwiftUI

/// The menu bar's Note menu as the App passes it in: SwiftUI menus update only from what the App gives them.
struct LoreMenuState: Equatable {
    /// Lore is in front: its items act, File's ⌘N item makes a note, and its keys win over the same keys elsewhere.
    let inFront: Bool
    /// A note is on the page.
    let note: Bool
    let drawerPinned: Bool
    /// Lore can be brought to the front: not locked, and no modal holds the window.
    let canOpen: Bool

    @MainActor init(_ model: LoreModel, inFront: Bool, canOpen: Bool = true) {
        self.inFront = inFront
        self.canOpen = canOpen
        note = inFront && model.place == .page && model.currentID != nil
        drawerPinned = model.drawerDocked
    }
}

/// The Note menu: Lore's keys, so they can be found. ⌘⌫ stays off it (it deletes in the text); the shortcut sheet
/// (⌘/) and the drawer's menu name it.
struct LoreCommands: Commands {
    let lore: LoreModel
    let state: LoreMenuState
    /// Brings Lore to the front.
    let show: @MainActor () -> Void

    /// An item that goes to Lore works from any screen, as the Go menu's does.
    private func jump(_ title: String, _ action: @escaping @MainActor () -> Void) -> some View {
        Button(title) {
            show()
            action()
        }
        .disabled(!state.canOpen)
    }

    /// Lore's keys exist only while Lore is in front (⌥⌘T is New Terminal… and ⌥⌘H Hide Others elsewhere).
    private func key(_ key: LoreKey) -> KeyboardShortcut? { state.inFront ? key.shortcut : nil }

    var body: some Commands {
        CommandMenu("Note") {
            jump("Today’s Note") { lore.openToday() }.keyboardShortcut(key(.today))
            jump("Go to a Note or Search…") { lore.openPalette() }
            jump("All Notes") { lore.showAll(.all) }
            jump("Search All Notes") { lore.showAll() }.keyboardShortcut(key(.findAll))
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
            jump("Edit Templates…") { lore.editTemplates() }
        }
    }
}

extension LoreModel {
    /// The shell's keys and launcher rows that reach Lore (it is in front by then).
    func run(_ action: ShellAction.Lore) {
        switch action {
        case .newNote: newNote()
        case .open(let id): open(id)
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
