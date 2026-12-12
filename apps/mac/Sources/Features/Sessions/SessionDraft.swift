import AinkradKit
import Foundation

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
