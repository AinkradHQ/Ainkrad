import SwiftUI

/// Every command the shell has, in one place, each with a shortcut a person can change (`ShortcutStore`): the menu bar
/// binds them, the launcher offers them, `ShellKeys` catches the ones that must leave text fields alone, Settings →
/// Keyboard lists and edits them, and `ShellModel.run` does them. The app is meant to be driven from the keyboard.
enum ShellShortcut: String, CaseIterable, Sendable {
    case goTo, newSession, newSessionAdvanced, newProject, addMachine, newTerminal, newTerminalAdvanced, addHost,
        settings
    case keyboardShortcuts, away
    case goDesktop, goSessions, goProjects, goMachines, goTerminals, goHosts, goLore, goDecisions, goBrain
    case showMachines, showRunning, showNotifications, showCore
    case newWindow, closeWindow, nextWindow, previousWindow, cycleWidth, fullScreen, overview
    case moveWindowLeft, moveWindowRight, stackWindow, unstackWindow
    case nextScreen, previousScreen, moveToNextScreen, moveToPreviousScreen, moveToNewScreen

    /// Where Settings → Keyboard lists it.
    enum Group: CaseIterable, Sendable {
        case anywhere, apps, topBar, windows, screens

        var title: String {
            switch self {
            case .anywhere: "Anywhere"
            case .apps: "Apps"
            case .topBar: "Top bar"
            case .windows: "Windows"
            case .screens: "Screens"
            }
        }

        var sub: String {
            switch self {
            case .anywhere: "Find, create and set up. ⌃⌘ and its first letter makes a project or a machine."
            case .apps: "⇧⌘ and the app's first letter, as in Finder's Go menu."
            case .topBar: "⌥⇧⌘ and the same letter: the app's menu in the top bar, not the app."
            case .windows: "⌘ and an arrow moves between windows; ⌥⌘ and an arrow moves the window."
            case .screens: "⌃⌘ and an arrow takes the window to another screen."
            }
        }

        var symbol: String {
            switch self {
            case .anywhere: "command"
            case .apps: "square.grid.2x2"
            case .topBar: "menubar.rectangle"
            case .windows: "macwindow"
            case .screens: "rectangle.split.3x1"
            }
        }
    }

    var group: Group {
        switch self {
        case .goTo, .newSession, .newSessionAdvanced, .newProject, .addMachine, .newTerminal, .newTerminalAdvanced,
            .addHost, .settings, .keyboardShortcuts, .away:
            .anywhere
        case .goDesktop, .goSessions, .goProjects, .goMachines, .goTerminals, .goHosts, .goLore, .goDecisions,
            .goBrain:
            .apps
        case .showMachines, .showRunning, .showNotifications, .showCore: .topBar
        case .newWindow, .closeWindow, .nextWindow, .previousWindow, .cycleWidth, .fullScreen, .overview,
            .moveWindowLeft, .moveWindowRight, .stackWindow, .unstackWindow:
            .windows
        case .nextScreen, .previousScreen, .moveToNextScreen, .moveToPreviousScreen, .moveToNewScreen: .screens
        }
    }

    /// The menu item's title.
    var title: String {
        switch self {
        case .goTo: "Go to or do…"
        case .newSession: "New AI Session"
        case .newSessionAdvanced: "New AI Session (advanced)…"
        case .newProject: "New Project…"
        case .addMachine: "Add Machine…"
        case .newTerminal: "New Terminal"
        case .newTerminalAdvanced: "New Terminal…"
        case .addHost: "Add Host…"
        case .settings: "Settings…"
        case .keyboardShortcuts: "Keyboard Shortcuts"
        case .away: "I’m Away"
        case .goDesktop: Route.home.title
        case .goSessions: Route.sessions.title
        case .goProjects: Route.projects.title
        case .goMachines: Route.machines.title
        case .goTerminals: Route.terminals.title
        case .goHosts: Route.hosts.title
        case .goLore: Route.lore.title
        case .goDecisions: Route.decisions.title
        case .goBrain: Route.brain.title
        case .showMachines: "Machines Menu"
        case .showRunning: "Running AI Sessions Menu"
        case .showNotifications: "Notifications"
        case .showCore: "Home Core Menu"
        case .newWindow: "New Window"
        case .closeWindow: "Close Window"
        case .nextWindow: "Next Window"
        case .previousWindow: "Previous Window"
        case .cycleWidth: "Change Width"
        case .fullScreen: "Full Screen"
        case .overview: "Overview"
        case .moveWindowLeft: "Move Window Left"
        case .moveWindowRight: "Move Window Right"
        case .stackWindow: "Stack with the Window Beside"
        case .unstackWindow: "Take Window out of Its Stack"
        case .nextScreen: "Next Screen"
        case .previousScreen: "Previous Screen"
        case .moveToNextScreen: "Move Window to Next Screen"
        case .moveToPreviousScreen: "Move Window to Previous Screen"
        case .moveToNewScreen: "Move Window to a New Screen"
        }
    }

    /// The launcher's icon for it.
    var symbol: String {
        switch self {
        case .goTo: "magnifyingglass"
        case .newSession, .newSessionAdvanced, .newProject, .addMachine, .newTerminal, .newTerminalAdvanced, .addHost:
            "plus"
        case .settings: Route.settings.symbol
        case .keyboardShortcuts: "keyboard"
        case .away: "figure.walk.departure"
        case .goDesktop: Route.home.symbol
        case .goSessions, .showRunning: Route.sessions.symbol
        case .goProjects: Route.projects.symbol
        case .goMachines, .showMachines: Route.machines.symbol
        case .goTerminals: Route.terminals.symbol
        case .goHosts: Route.hosts.symbol
        case .goLore: Route.lore.symbol
        case .goDecisions: Route.decisions.symbol
        case .goBrain: Route.brain.symbol
        case .showNotifications: "bell"
        case .showCore: "server.rack"
        case .newWindow: "macwindow.badge.plus"
        case .closeWindow: "xmark"
        case .nextWindow: "arrow.right"
        case .previousWindow: "arrow.left"
        case .cycleWidth: "arrow.left.and.right"
        case .fullScreen: "arrow.up.left.and.arrow.down.right"
        case .overview: "rectangle.3.group"
        case .moveWindowLeft: "arrow.left.to.line"
        case .moveWindowRight: "arrow.right.to.line"
        case .stackWindow: "rectangle.split.1x2"
        case .unstackWindow: "rectangle.split.2x1"
        case .nextScreen: "chevron.right"
        case .previousScreen: "chevron.left"
        case .moveToNextScreen: "arrow.right.square"
        case .moveToPreviousScreen: "arrow.left.square"
        case .moveToNewScreen: "plus.rectangle"
        }
    }

    /// The app a "go" command opens.
    var route: Route? {
        switch self {
        case .goDesktop: .home
        case .goSessions: .sessions
        case .goProjects: .projects
        case .goMachines: .machines
        case .goTerminals: .terminals
        case .goHosts: .hosts
        case .goLore: .lore
        case .goDecisions: .decisions
        case .goBrain: .brain
        case .settings: .settings
        default: nil
        }
    }

    /// Caught by `ShellKeys` only while no text is being edited, never bound to a menu item: a menu would take keys
    /// like ⌘← ⌘→ (start and end of line) from every text field.
    var outsideText: Bool {
        switch self {
        case .nextWindow, .previousWindow, .moveWindowLeft, .moveWindowRight, .stackWindow, .unstackWindow,
            .moveToNextScreen, .moveToPreviousScreen:
            true
        default: false
        }
    }

    var defaultCombo: KeyCombo? {
        switch self {
        case .goTo: KeyCombo("k")
        case .newSession: KeyCombo("n")
        case .newSessionAdvanced: KeyCombo("n", [.command, .option])
        case .newProject: KeyCombo("p", [.command, .control])
        case .addMachine: KeyCombo("m", [.command, .control])
        // ⌘T as in Terminal.app; ⌥ added for the sheet that asks where, as New AI Session (advanced) does.
        case .newTerminal: KeyCombo("t")
        case .newTerminalAdvanced: KeyCombo("t", [.command, .option])
        // ⌃⌘ and the first letter, as Add Machine; in Hosts ⌘N adds one too (File's New item says so there).
        case .addHost: KeyCombo("h", [.command, .control])
        case .settings: KeyCombo(",")
        case .keyboardShortcuts: KeyCombo("/")
        // ⌥⌘ as Decisions' own keys (Find, Pause Autonomy), but anywhere: leaving is said on the way out.
        case .away: KeyCombo("a", [.command, .option])
        // Each app by its first letter, as Finder's Go menu does (⇧⌘D Desktop, ⇧⌘A Applications).
        case .goDesktop: KeyCombo("d", [.command, .shift])
        case .goSessions: KeyCombo("a", [.command, .shift])
        case .goProjects: KeyCombo("p", [.command, .shift])
        case .goMachines: KeyCombo("m", [.command, .shift])
        case .goTerminals: KeyCombo("t", [.command, .shift])
        case .goHosts: KeyCombo("h", [.command, .shift])
        // L is Lore's Linked (⇧⌘L), so Lore takes the O of its name.
        case .goLore: KeyCombo("o", [.command, .shift])
        case .goDecisions: KeyCombo("i", [.command, .shift])
        case .goBrain: KeyCombo("b", [.command, .shift])
        // ⌥ added: the same object's menu in the top bar instead of its app.
        case .showMachines: KeyCombo("m", [.command, .shift, .option])
        case .showRunning: KeyCombo("a", [.command, .shift, .option])
        case .showNotifications: KeyCombo("n", [.command, .shift, .option])
        case .showCore: KeyCombo("c", [.command, .shift, .option])
        // Another window of Terminals or AI Sessions, as ⌘N is in apps whose ⌘N makes a document.
        case .newWindow: KeyCombo("n", [.command, .shift])
        case .closeWindow: KeyCombo("w")
        case .nextWindow: KeyCombo("right")
        case .previousWindow: KeyCombo("left")
        case .cycleWidth: KeyCombo("r")
        case .fullScreen: KeyCombo("f")
        case .overview: KeyCombo("o")
        case .moveWindowLeft: KeyCombo("left", [.command, .option])
        case .moveWindowRight: KeyCombo("right", [.command, .option])
        case .stackWindow: KeyCombo("down", [.command, .option])
        case .unstackWindow: KeyCombo("up", [.command, .option])
        // ⌃← ⌃→ belong to macOS (Spaces), so the strip uses Safari's next and previous tab keys; a swipe works too.
        case .nextScreen: KeyCombo("]", [.command, .shift])
        case .previousScreen: KeyCombo("[", [.command, .shift])
        case .moveToNextScreen: KeyCombo("right", [.command, .control])
        case .moveToPreviousScreen: KeyCombo("left", [.command, .control])
        case .moveToNewScreen: KeyCombo("n", [.command, .control])
        }
    }

    /// Its keys now, nil when the person removed them.
    @MainActor var combo: KeyCombo? { ShortcutStore.shared.combo(self) }

    /// For a menu item or a button; nil when it has none.
    @MainActor var shortcut: KeyboardShortcut? { combo?.shortcut }

    /// Its keys as the Mac writes them ("⇧⌘]"), or "" when it has none.
    @MainActor var keys: String { combo?.display ?? "" }

    /// The title with its keys, for a tooltip or a hint: "Close Window (⌘W)".
    @MainActor var help: String { keys.isEmpty ? title : "\(title) (\(keys))" }
}
