import SwiftUI

/// Every screen the shell can show. Features link to each other only through this enum: a feature folder never
/// imports another feature's types.
enum Route: String, CaseIterable, Hashable, Sendable {
    case home, sessions, projects, machines, terminals, hosts, lore, decisions, brain, settings

    var title: String {
        switch self {
        case .home: "Desktop"
        case .sessions: "AI Sessions"
        case .projects: "Projects"
        case .machines: "Machines"
        case .terminals: "Terminals"
        case .hosts: "Hosts"
        case .lore: "Lore"
        case .decisions: "Decisions"
        case .brain: "Brain"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .home: "desktopcomputer"
        case .sessions: "display"
        case .projects: "square.grid.2x2"
        case .machines: "rectangle.split.1x2"
        case .terminals: "terminal"
        case .hosts: "point.3.connected.trianglepath.dotted"
        case .lore: "book.closed"
        case .decisions: "signpost.right.and.left"
        case .brain: "brain"
        case .settings: "slider.horizontal.3"
        }
    }

    /// The command that opens it: ⇧⌘ and the app's first letter, ⌘, for Settings, unless the person changed them.
    var command: ShellShortcut {
        switch self {
        case .home: .goDesktop
        case .sessions: .goSessions
        case .projects: .goProjects
        case .machines: .goMachines
        case .terminals: .goTerminals
        case .hosts: .goHosts
        case .lore: .goLore
        case .decisions: .goDecisions
        case .brain: .goBrain
        case .settings: .settings
        }
    }

    @MainActor var key: String { command.keys }

    /// The apps with their own screen and number, in launcher order: every route but Settings.
    static let apps = allCases.filter { $0 != .settings }
}

/// What the shell can do besides going somewhere. The real flows arrive with their stories (E2-2, E3); until then
/// each one says so in a toast.
enum ShellAction: Hashable, Sendable {
    case newSession
    case newSessionAdvanced
    case addMachine
    case newProject
    /// ⌘T: a terminal at once; ⌥⌘T: the sheet.
    case newTerminal
    case newTerminalAdvanced
    /// ⌃⌘H from anywhere, ⌘N in Hosts: the Add Host sheet.
    case addHost
    /// Answer an open question: allow once, or reject.
    case answer(id: String, ask: String, allow: Bool)
    /// Open one AI Session in its window.
    case openSession(id: String)
    /// Open Decisions on one waiting decision.
    case openDecision(id: String)
    /// Connect to a host (the launcher's Return on a host).
    case connectHost(id: String)
    /// Something in Lore, from the launcher anywhere or the shell's keys while Lore is in front.
    case lore(Lore)

    enum Lore: Hashable, Sendable {
        case newNote, today, allNotes, palette, shortcuts
        case search(String)
        /// One note, by id (the launcher's note rows).
        case open(String)
    }
}
