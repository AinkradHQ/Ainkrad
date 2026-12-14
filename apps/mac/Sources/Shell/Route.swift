import SwiftUI

/// Every screen the shell can show. Features link to each other only through this enum: a feature folder never
/// imports another feature's types.
enum Route: String, CaseIterable, Hashable, Sendable {
    case home, sessions, projects, machines, terminals, settings

    var title: String {
        switch self {
        case .home: "Desktop"
        case .sessions: "AI Sessions"
        case .projects: "Projects"
        case .machines: "Machines"
        case .terminals: "Terminals"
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
    /// Answer an open question: allow once, or reject.
    case answer(id: String, allow: Bool)
    /// Open one AI Session in its window.
    case openSession(id: String)
}
