/// Every screen the shell can show. Features link to each other only through this enum: a feature folder never
/// imports another feature's types.
enum Route: String, CaseIterable, Hashable, Sendable {
    case home, sessions, projects, machines

    var title: String {
        switch self {
        case .home: "Home"
        case .sessions: "AI Sessions"
        case .projects: "Projects"
        case .machines: "Machines"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .sessions: "display"
        case .projects: "square.grid.2x2"
        case .machines: "rectangle.split.1x2"
        }
    }

    /// ⌘1 to ⌘4, in sidebar order.
    var number: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }
    var key: String { "⌘\(number)" }
}

/// What the shell can do besides going somewhere. The real flows arrive with their stories (E2-2, E3); until then
/// each one says so in a toast.
enum ShellAction: Hashable, Sendable {
    case newSession
    case newSessionAdvanced
    case addMachine
    case newProject
    /// Answer an open question: allow once, or reject.
    case answer(id: String, allow: Bool)
}
