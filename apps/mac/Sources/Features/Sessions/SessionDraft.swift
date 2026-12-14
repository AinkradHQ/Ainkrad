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
    /// The account picked in the composer: "" is Auto, a login id pins it; nil follows Settings.
    var account: String?
    /// Settings → AI Sessions' defaults, used for each choice left open; empty changes nothing.
    var preset = SessionPreset()

    /// The project it starts in: the one picked, else the one worked in last, else the first.
    func project(in stores: CoreStores) -> Project? {
        if let project, let picked = stores.projects[project] { return picked }
        let last = stores.sessions.records.first.flatMap { stores.projects[$0.projectId] }
        return last ?? stores.projects.records.first
    }

    /// The machine it runs on: the one picked, else Settings' machine while it is online, else the project's own while it
    /// is online, else the first online one with an agent ready, else the project's own (it waits for it).
    func runner(in stores: CoreStores) -> Runner? {
        if let runner, let picked = stores.runners[runner] { return picked }
        if let id = preset.machine, let preferred = stores.runners[id], preferred.online { return preferred }
        let own = project(in: stores)?.runnerId.flatMap { stores.runners[$0] }
        if let own, own.online { return own }
        let ready = stores.runners.records.first { $0.online && $0.agents.contains(where: \.ready) }
        return ready ?? own ?? stores.runners.records.first(where: \.online) ?? stores.runners.records.first
    }

    /// Why it runs somewhere other than the project's own machine, or nil when it doesn't.
    func runnerReason(in stores: CoreStores) -> String? {
        guard runner == nil, preset.machine.flatMap({ stores.runners[$0] })?.online != true,
            let own = project(in: stores)?.runnerId.flatMap({ stores.runners[$0] }), !own.online,
            let chosen = runner(in: stores), chosen.id != own.id
        else { return nil }
        return "\(own.name) is offline, so it runs on \(chosen.name)."
    }

    /// The modes the chosen agent offers, its own first mode first; empty when its machine hasn't said.
    func modes(in stores: CoreStores) -> [Components.Schemas.Choice] {
        let id = agent(in: stores)
        return agents(in: stores).first { $0.id == id }?.modes ?? []
    }

    /// The mode it starts in: the one picked if the agent offers it, else Settings' default as the agent names it, else
    /// nil (the agent's own first).
    func startMode(in stores: CoreStores) -> String? {
        let offered = modes(in: stores)
        if let mode, offered.contains(where: { $0.id == mode }) { return mode }
        if let own = agent(in: stores).flatMap({ preset.modes[$0] }), offered.contains(where: { $0.id == own }) {
            return own
        }
        return preset.mode.pick(in: offered)
    }

    /// The models the chosen agent offers, its default first; empty when its machine hasn't said.
    func models(in stores: CoreStores) -> [Components.Schemas.Choice] {
        let id = agent(in: stores)
        return agents(in: stores).first { $0.id == id }?.models ?? []
    }

    /// The model it starts on: the one picked if the agent offers it, else Settings' default as the agent names it, else
    /// nil (the agent's default).
    func startModel(in stores: CoreStores) -> String? {
        let offered = models(in: stores)
        if let model, offered.contains(where: { $0.id == model }) { return model }
        if let own = agent(in: stores).flatMap({ preset.models[$0] }), offered.contains(where: { $0.id == own }) {
            return own
        }
        return preset.model.pick(in: offered)
    }

    /// The agents that machine can run now.
    func agents(in stores: CoreStores) -> [Components.Schemas.AgentInfo] {
        runner(in: stores)?.agents.filter(\.ready) ?? []
    }

    /// The agent it uses: the one picked if that machine has it, else Settings' default if it has that, else the
    /// machine's first; nil when it has none ready.
    func agent(in stores: CoreStores) -> String? {
        let ready = agents(in: stores).map(\.id)
        if let agent, ready.contains(agent) { return agent }
        if let preferred = preset.agent, ready.contains(preferred) { return preferred }
        return ready.first
    }

    /// The chosen agent's accounts, first tried first.
    func accounts(in stores: CoreStores) -> [Login] {
        let id = agent(in: stores)
        return stores.logins.records.filter { $0.agent == id }.sorted { $0.priority < $1.priority }
    }

    /// The account to pin (`login_id`): the composer's pick, else Settings' for this agent; nil is Auto, or an account
    /// that no longer exists.
    func loginID(in stores: CoreStores) -> String? {
        guard let id = agent(in: stores) else { return nil }
        let choice = account ?? preset.pinned[id] ?? ""
        return accounts(in: stores).contains { $0.id == choice } ? choice : nil
    }

    /// What the account chip says (`LoginAccount.chipTitle`).
    func accountTitle(in stores: CoreStores) -> String {
        LoginAccount.chipTitle(accounts(in: stores).map(LoginAccount.init), pinned: loginID(in: stores))
    }
}

extension Operations.CreateSession.Input.Body.JsonPayload {
    /// Fills what the body leaves open with the draft's mode, model and pinned account (Settings → AI Sessions), as
    /// the composer does: for starts from Projects and for Try Again.
    @MainActor func withDefaults(of draft: SessionDraft, in stores: CoreStores) -> Self {
        var body = self
        body.mode = body.mode ?? draft.startMode(in: stores)
        body.model = body.model ?? draft.startModel(in: stores)
        body.loginId = body.loginId ?? draft.loginID(in: stores)
        return body
    }
}
