import AinkradKit
import Foundation

/// How much an AI Session may do before it asks: the agent's own modes (ACP), named the way people say them.
enum SessionMode: String, CaseIterable, Identifiable {
    case ask = "default"
    case edits = "acceptEdits"
    case plan

    var id: String { rawValue }

    init(_ raw: String?) { self = raw.flatMap(SessionMode.init(rawValue:)) ?? .ask }

    var title: String {
        switch self {
        case .ask: "Ask before edits"
        case .edits: "Allow edits"
        case .plan: "Plan first"
        }
    }

    var symbol: String {
        switch self {
        case .ask: "hand.raised"
        case .edits: "pencil"
        case .plan: "list.bullet.rectangle"
        }
    }
}

/// What a new AI Session will be, before it starts: the words, and where and how it runs. Each choice left open falls
/// back to a sensible one, so a person can just type and press Return.
@MainActor
struct SessionDraft {
    var text = ""
    var project: String?
    var runner: String?
    var agent: String?
    var mode = SessionMode.ask

    /// The project it starts in: the one picked, else the one worked in last, else the first.
    func project(in stores: CoreStores) -> Project? {
        if let project, let picked = stores.projects[project] { return picked }
        let last = stores.sessions.records.first.flatMap { stores.projects[$0.projectId] }
        return last ?? stores.projects.records.first
    }

    /// The machine it runs on: the one picked, else the project's own, else the first one online.
    func runner(in stores: CoreStores) -> Runner? {
        if let runner, let picked = stores.runners[runner] { return picked }
        if let own = project(in: stores)?.runnerId.flatMap({ stores.runners[$0] }) { return own }
        return stores.runners.records.first(where: \.online) ?? stores.runners.records.first
    }

    /// The agents that machine can run now.
    func agents(in stores: CoreStores) -> [Components.Schemas.AgentInfo] {
        runner(in: stores)?.agents.filter(\.ready) ?? []
    }

    /// The agent it uses: the one picked if that machine has it, else the machine's first; nil when it has none ready.
    func agent(in stores: CoreStores) -> String? {
        let ready = agents(in: stores).map(\.id)
        if let agent, ready.contains(agent) { return agent }
        return ready.first
    }
}

extension CoreError {
    /// What went wrong when starting or sending, in words a person can act on.
    var line: String {
        switch self {
        case .unreachable: "Can't reach the Core. Check it's running, then try again."
        case .runnerOffline: "That machine is offline. Pick another, or start it."
        case .invalid(let message, _), .conflict(let message), .notFound(let message): message
        case .rateLimited: "Too many tries. Wait a minute, then try again."
        case .unauthenticated: "This Mac isn't paired with the Core any more. Pair it again."
        case .incompatible: "The app and the Core don't match. Update the older one."
        case .cursorExpired, .unexpected: "That didn't work. Try again."
        }
    }
}
