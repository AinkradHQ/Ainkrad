import AinkradKit
import Foundation

/// What a new AI Session will be, before it starts: the words, and where and how it runs. Each choice left open falls
/// back to a sensible one, so a person can just type and press Return.
@MainActor
struct SessionDraft {
    /// The words, and what was pasted into them.
    var prompt = PromptDraft()
    var text: String {
        get { prompt.text }
        set { prompt.text = newValue }
    }
    /// The images and files that go with the first prompt.
    var attachments: [Attachment] = []
    var project: String?
    /// A branch or an open pull request of one of the project's repos to go on with; nil starts from each repo's
    /// default branch, and the agent makes its own branches.
    var start: StartFocus?
    /// The machine picked; "" is "any machine" (Core picks); nil follows Settings.
    var runner: String?
    var agent: String?
    /// The mode picked, by the agent's own id; nil starts it in the agent's own first mode.
    var mode: String?
    /// The model picked, by the agent's own id; "" is Auto (Core picks); nil follows Settings.
    var model: String?
    /// The account picked in the composer: "" is Auto, a login id pins it; nil follows Settings.
    var account: String?
    /// Settings → AI Sessions' defaults, used for each choice left open; empty changes nothing.
    var preset = SessionPreset()

    /// What it starts on, while that repo is one of `project`'s: a pick made for another project doesn't count.
    func start(in project: Project) -> StartFocus? {
        start.flatMap { start in project.repoList.contains { $0.name == start.repo } ? start : nil }
    }

    /// Its first prompt went out with `attached`: the words, those files and the start go; the rest stays for the
    /// next one.
    mutating func sent(_ attached: [Attachment]) {
        prompt = PromptDraft()
        attachments.removeAll(where: attached.contains)
        start = nil
    }

    /// The project it starts in: the one picked, else the one worked in last, else the first.
    func project(in stores: CoreStores) -> Project? {
        if let project, let picked = stores.projects[project] { return picked }
        let last = stores.sessions.records.first.flatMap { stores.projects[$0.projectId] }
        return last ?? stores.projects.records.first
    }

    /// The machine the person chose (picked here, or Settings' while it is online), which Core keeps; nil lets Core pick
    /// one that fits.
    func pinned(in stores: CoreStores) -> Runner? {
        if let runner { return stores.runners[runner] }
        if let id = preset.machine, let preferred = stores.runners[id], preferred.online { return preferred }
        return nil
    }

    /// The machine it likely runs on, for the composer's choices: the pinned one, else the first online one with an
    /// agent ready, else any online one, else the first (it waits for it). Core picks among the online ones when nothing
    /// is pinned.
    func runner(in stores: CoreStores) -> Runner? {
        if let pinned = pinned(in: stores) { return pinned }
        let ready = stores.runners.records.first { $0.online && $0.agents.contains(where: \.ready) }
        return ready ?? stores.runners.records.first(where: \.online) ?? stores.runners.records.first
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
        // A machine's check has no login, so it rarely lists modes: an id this agent gave a session before is sent
        // as is, and the machine skips it if the agent doesn't offer it (every session started in Manual, 2026-12-26).
        let ok = { (id: String) in offered.isEmpty || offered.contains { $0.id == id } }
        if let mode, ok(mode) { return mode }
        if let own = agent(in: stores).flatMap({ preset.modes[$0] }), ok(own) { return own }
        return preset.mode.pick(in: offered)
    }

    /// The models the chosen agent offers, its default first; empty when its machine hasn't said.
    func models(in stores: CoreStores) -> [Components.Schemas.Choice] {
        let id = agent(in: stores)
        return agents(in: stores).first { $0.id == id }?.models ?? []
    }

    /// The model it starts on: the one picked if the agent offers it, else Settings' default as the agent names it, else
    /// nil (Auto: Core picks it, and may move the session to a stronger one).
    func startModel(in stores: CoreStores) -> String? {
        if model == "" { return nil }
        let offered = models(in: stores)
        // As with the mode: the machine checks it against what the agent offers.
        let ok = { (id: String) in offered.isEmpty || offered.contains { $0.id == id } }
        if let model, ok(model) { return model }
        if let own = agent(in: stores).flatMap({ preset.models[$0] }), ok(own) {
            return own
        }
        return preset.model.pick(in: offered)
    }

    /// Whether Core would refuse a start for want of a machine: none is pinned and none is online. (A pinned machine
    /// that is offline is fine: the session waits for it.)
    func noMachineOnline(in stores: CoreStores) -> Bool {
        pinned(in: stores) == nil && !stores.runners.records.contains(where: \.online)
    }

    /// The agents it can start with now, as Core would allow: ready on the machine and with a usable account in Core
    /// (`MachineFacts.agents`). The pinned machine's, else the union over the online machines (Core picks one that has
    /// the agent); with none online, those of the machine shown (a start is refused until one connects). An agent
    /// several machines have is the one that names its modes and models: with "Any machine" the first machine's
    /// entry won, and when that one listed none the mode and model pickers were gone (2027-01-01 walk).
    func agents(in stores: CoreStores) -> [Components.Schemas.AgentInfo] {
        let accounts = stores.logins.records.map(LoginAccount.init)
        func ready(_ machines: [Runner]) -> [Components.Schemas.AgentInfo] {
            let all = machines.flatMap { MachineFacts.agents($0, accounts: accounts).filter(\.ready) }
            let says = { (agent: Components.Schemas.AgentInfo) in (agent.modes ?? []).count + (agent.models ?? []).count
            }
            var seen = Set<String>()
            return all.filter { seen.insert($0.id).inserted }.map { first in
                all.filter { $0.id == first.id }.max { says($0) < says($1) } ?? first
            }
        }
        let found = ready(pinned(in: stores).map { [$0] } ?? stores.runners.records.filter(\.online))
        return found.isEmpty ? ready(runner(in: stores).map { [$0] } ?? []) : found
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

    /// A session's message, for a new one in its project, started as Settings say: with its own agent on its own
    /// machine, unless another `agent` or `runner` is named. Nobody typed it here, and what was pasted into it is
    /// marked only in the session it comes from: all of it is sent as marked.
    @MainActor static func again(
        _ session: Session, _ text: String, agent: String? = nil, runner: String? = nil, defaults: UserDefaults,
        in stores: CoreStores
    ) -> Self {
        let (agent, runner) = (agent ?? session.agent, runner ?? session.runnerId)
        return Self(
            projectId: session.projectId, agent: agent, prompt: text,
            pasted: PastedText.foreign(text).ranges(in: text), typed: false, runnerId: runner
        )
        .withSettings(defaults)
        .withDefaults(
            of: SessionDraft(project: session.projectId, runner: runner, agent: agent, preset: .stored(defaults)),
            in: stores)
    }
}
