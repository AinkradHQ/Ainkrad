import AinkradKit
import Foundation

/// The icon for one of an agent's modes. The modes and their names come from the agent; only the picture is ours.
enum ModeSymbol {
    static func of(_ id: String?) -> String {
        let id = (id ?? "").lowercased()
        if id.contains("plan") { return "list.bullet.rectangle" }
        if id.contains("bypass") || id.contains("full") || id.contains("yolo") { return "bolt" }
        if id.contains("auto") { return "wand.and.stars" }
        if id.contains("edit") || id.contains("write") { return "pencil" }
        if id.contains("read") { return "eye" }
        return "hand.raised"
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
    /// The mode picked, by the agent's own id; nil starts it in the agent's own first mode.
    var mode: String?
    /// The model picked, by the agent's own id; nil starts it on the agent's default.
    var model: String?

    /// The project it starts in: the one picked, else the one worked in last, else the first.
    func project(in stores: CoreStores) -> Project? {
        if let project, let picked = stores.projects[project] { return picked }
        let last = stores.sessions.records.first.flatMap { stores.projects[$0.projectId] }
        return last ?? stores.projects.records.first
    }

    /// The machine it runs on: the one picked, else the project's own while it is online, else the first online one
    /// with an agent ready, else the project's own (it waits for it).
    func runner(in stores: CoreStores) -> Runner? {
        if let runner, let picked = stores.runners[runner] { return picked }
        let own = project(in: stores)?.runnerId.flatMap { stores.runners[$0] }
        if let own, own.online { return own }
        let ready = stores.runners.records.first { $0.online && $0.agents.contains(where: \.ready) }
        return ready ?? own ?? stores.runners.records.first(where: \.online) ?? stores.runners.records.first
    }

    /// Why it runs somewhere other than the project's own machine, or nil when it doesn't.
    func runnerReason(in stores: CoreStores) -> String? {
        guard runner == nil, let own = project(in: stores)?.runnerId.flatMap({ stores.runners[$0] }), !own.online,
            let chosen = runner(in: stores), chosen.id != own.id
        else { return nil }
        return "\(own.name) is offline, so it runs on \(chosen.name)."
    }

    /// The modes the chosen agent offers, its own first mode first; empty when its machine hasn't said.
    func modes(in stores: CoreStores) -> [Components.Schemas.Choice] {
        let id = agent(in: stores)
        return agents(in: stores).first { $0.id == id }?.modes ?? []
    }

    /// The mode it starts in: the one picked if the agent offers it, else nil (the agent's own first).
    func startMode(in stores: CoreStores) -> String? {
        guard let mode, modes(in: stores).contains(where: { $0.id == mode }) else { return nil }
        return mode
    }

    /// The models the chosen agent offers, its default first; empty when its machine hasn't said.
    func models(in stores: CoreStores) -> [Components.Schemas.Choice] {
        let id = agent(in: stores)
        return agents(in: stores).first { $0.id == id }?.models ?? []
    }

    /// The model it starts on: the one picked if the agent offers it, else nil (the agent's default).
    func startModel(in stores: CoreStores) -> String? {
        guard let model, models(in: stores).contains(where: { $0.id == model }) else { return nil }
        return model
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

extension CoreStores {
    /// How many more sessions a machine can run now, like "2 of 4 free"; nil when it hasn't said how many it runs.
    func slots(of runner: Runner) -> String? {
        guard let total = runner.slots, total > 0 else { return nil }
        // A Ready session gives its slot up when another needs it: only running ones count.
        let busy = sessions.records.filter {
            $0.runnerId == runner.id && [.starting, .working, .asking].contains($0.state)
        }.count
        return busy >= total ? "all \(total) busy, it waits" : "\(total - busy) of \(total) free"
    }
}
