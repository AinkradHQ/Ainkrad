import AinkradUI
import AppKit
import SwiftUI

/// The menu bar: every command, at the keys the person gave it (Settings → Keyboard). File makes things, Go opens apps
/// and the top bar's menus, Tile arranges tiles and screens, and each app has a menu of what it can do. The commands
/// `ShellKeys` catches (they must leave text fields alone) are listed without keys. Settings (⌘,) opens over the
/// screen, or as a window on the strip (Settings → Appearance → Open Settings).
struct ShellCommands: Commands {
    let shell: ShellModel
    @ObservedObject var keys: ShortcutStore
    /// What the menus show (`MenuMirror`): the models are only for the items' actions.
    let menus: MenuMirror.State
    let sessionDetail: SessionMenuDetail
    let windows: AppWindows
    let hosts: HostsModel
    let lore: LoreModel
    let projects: ProjectsModel
    let decisions: DecisionsModel
    let brain: BrainModel
    @AppStorage(AppTheme.key) private var theme = AppTheme.system

    /// No Core yet: every item shows, greyed out, until Setup is done.
    private var locked: Bool { menus.locked }
    /// The Terminal menu, and whether ⌘W detaches.
    private var terminalMenu: TerminalMenuState { menus.terminal }
    private var hostMenu: HostMenuState { menus.host }
    private var loreMenu: LoreMenuState { menus.lore }
    /// The Terminal menu acts on the Terminals window in front; read when an item is chosen, never in `body`.
    private var terminals: TerminalsModel { windows.frontTerminals }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            item(.settings)
            item(.away, title: menus.away ? "I’m Back" : nil)
        }
        CommandGroup(replacing: .newItem) {
            item(
                .newSession,
                title: hostMenu.inFront
                    ? ShellShortcut.addHost.title
                    : loreMenu.inFront ? "New Note" : menus.addsModel ? "Add Model…" : nil)
            item(.newSessionAdvanced)
            Divider()
            item(.newProject)
            item(.addMachine)
            Divider()
            item(.newTerminal)
            item(.newTerminalAdvanced)
            Divider()
            item(.addHost)
        }
        // ⌘W closes the Settings overlay or the focused window on the strip; the desktop has none to close.
        CommandGroup(replacing: .saveItem) {
            item(.newWindow)
            item(.closeWindow, title: terminalMenu.open ? "Detach Terminal" : nil)
        }
        CommandMenu("Go") {
            item(.goTo)
            Divider()
            items(.apps)
            Divider()
            items(.topBar)
        }
        CommandGroup(before: .toolbar) {
            Picker("Appearance", selection: $theme) {
                ForEach([AppTheme.night, .day, .system], id: \.self) { Text($0.tileTitle).tag($0) }
            }
        }
        appMenus
        // One word, "tile", for Ainkrad's own, so the Mac's Window menu keeps its words to itself.
        CommandMenu("Tile") {
            items(.windows, except: [.closeWindow, .newWindow])
            Divider()
            items(.screens)
        }
        CommandGroup(replacing: .help) { item(.keyboardShortcuts) }
        // ⌥⌘H is Lore's History while Lore is in front (macOS's Hide Others otherwise).
        CommandGroup(replacing: .appVisibility) {
            Button("Hide Ainkrad") { NSApp.hide(nil) }.keyboardShortcut("h")
            Button("Hide Others") { NSApp.hideOtherApplications(nil) }
                .keyboardShortcut(loreMenu.inFront ? nil : KeyboardShortcut("h", modifiers: [.command, .option]))
            Button("Show All") { NSApp.unhideAllApplications(nil) }
        }
    }

    /// Each app's menu, in the apps' order. Apart from `body`, which takes ten entries at most.
    @CommandsBuilder private var appMenus: some Commands {
        SessionCommands(windows: windows, state: menus.session, detail: sessionDetail)
        ProjectCommands(projects: projects, state: menus.project)
        // The open terminal's actions, so their keys can be found (the header's icons say them too). ⌘W (Detach)
        // is File's Close item; ⌘⌫ (End…) stays off the menu, so it never takes the key from a text field.
        CommandMenu("Terminal") {
            Button(terminalMenu.splitTitle) { terminals.toggleSplit() }.keyboardShortcut(TerminalKey.split.shortcut)
                .disabled(!terminalMenu.splitEnabled)
            Button(terminalMenu.focusTitle) { terminals.toggleFocus() }.keyboardShortcut(TerminalKey.focus.shortcut)
                .disabled(!terminalMenu.open)
            Divider()
            Button("Next Terminal") { terminals.cycle(1) }.keyboardShortcut(TerminalKey.next.shortcut)
                .disabled(!terminalMenu.open)
            Button("Previous Terminal") { terminals.cycle(-1) }.keyboardShortcut(TerminalKey.previous.shortcut)
                .disabled(!terminalMenu.open)
            Divider()
            Button("End Terminal…") { if let id = terminals.current?.id { terminals.askEnd(id) } }
                .disabled(!terminalMenu.open)
        }
        HostCommands(hosts: hosts, state: hostMenu)
        LoreCommands(lore: lore, state: loreMenu) { [shell] in shell.go(.lore) }
        DecisionsCommands(decisions: decisions, state: menus.decisions)
        BrainCommands(brain: brain, state: menus.brain)
    }

    /// A shell key Lore takes while it is in front: ⌥⌘T is its Today's Note there (New Terminal… elsewhere).
    private func yields(_ command: ShellShortcut) -> Bool {
        loreMenu.inFront && keys.combo(command) == LoreKey.today.combo
    }

    @ViewBuilder private func items(_ group: ShellShortcut.Group, except: [ShellShortcut] = []) -> some View {
        ForEach(ShellShortcut.allCases.filter { $0.group == group && !except.contains($0) }, id: \.self) { item($0) }
    }

    private func item(_ command: ShellShortcut, title: String? = nil) -> some View {
        Button(title ?? command.title) { shell.run(command) }
            .keyboardShortcut(command.outsideText || yields(command) ? nil : keys.combo(command)?.shortcut)
            // A modal holds the window until it closes; ⌘W still reaches it, to close it.
            .disabled(locked || (shell.modalOpen && command != .closeWindow))
    }
}
