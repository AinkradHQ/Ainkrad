import AinkradKit
import AinkradUI
import SwiftUI

/// The start screen: what shows when no AI Session is open. A heading, where it will run, the box to describe the task,
/// three ideas to start from, and the sessions to pick up again. Typing and Return is all it takes.
struct SessionStart: View {
    @Environment(SessionsModel.self) private var model
    @FocusState private var typing: Bool
    /// Settings → AI Sessions → Send with.
    @AppStorage(Prefs.sendKey) private var sendKey: CoreSendKey

    /// The widest the start screen's column, and an open session's conversation, get.
    static let width: CGFloat = 720
    /// The box's height while empty: room for a few lines of task.
    private static let boxHeight = Space.s8 + Space.s4

    var body: some View {
        @Bindable var model = model
        let first = model.stores.sessions.loaded && model.stores.sessions.records.isEmpty
        VStack(spacing: 0) {
            SidebarToggle().frame(maxWidth: .infinity, alignment: .leading).padding(Space.s4)
            ScrollView {
                VStack(spacing: Space.s6) {
                    VStack(spacing: Space.s2) {
                        Text(first ? "Start your first AI Session" : "What should we work on?")
                            .coreFont(size: MacTextSize.greeting, weight: .bold)
                            .foregroundStyle(GlassInk.primary)
                        Text(
                            first
                                ? "Say what you want done. It works on one of your machines while you do something else."
                                : "Say what you want done. It works on its own and asks when it needs you."
                        )
                        .coreFont(size: MacTextSize.body)
                        .foregroundStyle(GlassInk.secondary)
                        .multilineTextAlignment(.center)
                    }
                    VStack(spacing: Space.s3) {
                        WhereLine()
                        if model.draft.noMachineOnline(in: model.stores) {
                            CoreNotice(
                                symbol: "bolt.horizontal", title: "No machine is online",
                                text: "An AI Session can start once a machine connects.", tone: .caution)
                        } else if let runner = model.draft.pinned(in: model.stores), !runner.online {
                            CoreNotice(
                                symbol: "bolt.horizontal", title: "\(runner.name) is offline",
                                text: "An AI Session started now waits, and begins when it connects.", tone: .caution)
                        }
                        if let runner = model.draft.pinned(in: model.stores), runner.online,
                            model.draft.agents(in: model.stores).isEmpty
                        {
                            CoreNotice(
                                symbol: "shippingbox", title: "No agent is ready on \(runner.name)",
                                text: "Install one from its page in Machines, or pick another machine.", tone: .caution
                            ) {
                                Button("Open \(runner.name)") { model.openMachine(runner.id) }
                                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                            }
                        }
                        if let problem = model.problem {
                            CoreNotice(symbol: "exclamationmark.triangle", title: problem, tone: .critical)
                        }
                        if !model.draft.attachments.isEmpty {
                            AttachmentStrip(images: model.draft.attachments) { model.detach($0) }
                        }
                        CorePromptBox(
                            "Describe the task…", text: $model.draft.text, minHeight: Self.boxHeight,
                            busy: model.sending, sendKey: sendKey, focus: $typing,
                            hasExtras: !model.draft.attachments.isEmpty,
                            paste: { [model] board in
                                let found = Attachment.pasted(board)
                                guard !found.isEmpty else { return false }
                                model.attach(found)
                                return true
                            },
                            send: { Task { await model.start() } }
                        ) {
                            CoreIconButton(symbol: "paperclip", label: "Attach images or files") {
                                model.attach(pickAttachments())
                            }
                            .help("Attach images or files to send with your first message, or drop or paste them")
                            AgentPicker()
                            AccountPicker()
                            ModePicker()
                            ModelPicker()
                        }
                    }
                    if !first { PickUp() }
                }
                .frame(maxWidth: Self.width)
                .padding(.horizontal, Space.s6)
                .padding(.vertical, Space.s8)
                .frame(maxWidth: .infinity)
                .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
                    Attachment.load(providers) { [model] in model.attach([$0]) }
                    return true
                }
            }
            .scrollIndicators(.never)
            .defaultScrollAnchor(.center)
        }
        .onChange(of: model.focusRequest, initial: true) { typing = true }
    }
}

/// "Orbit ▾ on a new branch from main, on studio-mac ▾ · online": where the next session runs, each part a dropdown.
private struct WhereLine: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let stores = model.stores
        let project = model.draft.project(in: stores)
        let runner = model.draft.runner(in: stores)
        let pinned = model.draft.pinned(in: stores)
        HStack(spacing: Space.s1) {
            CoreQuietPicker(symbol: "folder", title: project?.name ?? "No project", help: "Pick the project") {
                stores.projects.records.map { item in
                    CoreDropdownItem(item.name, id: item.id, symbol: "folder", checked: item.id == project?.id) {
                        model.draft.project = item.id
                    }
                }
            }
            // The agent makes its own branches from here. Without a stored branch, it starts from the repo's default one.
            Group {
                if let base = project?.defaultBranch {
                    Text("starting from ") + Text(base).fontWeight(.semibold) + Text(", on")
                } else {
                    Text("starting from its default branch, on")
                }
            }
            .coreFont(size: MacTextSize.detail)
            .foregroundStyle(GlassInk.secondary)
            CoreQuietPicker(
                symbol: "server.rack", title: pinned?.name ?? (runner == nil ? "No machine" : "any machine"),
                help: "Pick the machine, or let Core pick one that's free"
            ) {
                [
                    CoreDropdownItem(
                        "Any machine", id: "", symbol: "server.rack", checked: pinned == nil, note: "Core picks"
                    ) { model.draft.runner = "" }
                ]
                    + stores.runners.records.map { item in
                        CoreDropdownItem(
                            item.name, id: item.id, symbol: "server.rack", enabled: item.online,
                            checked: item.id == pinned?.id, note: note(item)
                        ) { model.draft.runner = item.id }
                    }
            }
            if let runner = pinned {
                Text(runner.online ? "· " + (note(runner) ?? "online") : "· offline")
                    .coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.tertiary)
            }
        }
        .lineLimit(1)
    }
}

extension WhereLine {
    /// A machine's note in the menu: offline, no agent ready there, or its free slots. Picking a machine without the
    /// agent gave no hint before (2026-12-25 walk).
    fileprivate func note(_ runner: Runner) -> String? {
        guard runner.online else { return "Offline" }
        let stores = model.stores
        let accounts = stores.logins.records.map(LoginAccount.init)
        let ready = MachineFacts.agents(runner, accounts: accounts).filter(\.ready)
        return ready.isEmpty ? "No agent ready" : stores.slots(of: runner)
    }
}

/// The agent and model the next session uses, from what its machine can run.
private struct AgentPicker: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let stores = model.stores
        let agents = model.draft.agents(in: stores)
        let current = model.draft.agent(in: stores)
        let name = agents.first(where: { $0.id == current })?.name ?? "No agent ready"
        CoreQuietPicker(symbol: "sparkle", mark: current, title: name, help: "Pick the agent") {
            agents.map { agent in
                CoreDropdownItem(agent.name, id: agent.id, checked: agent.id == current) {
                    model.draft.agent = agent.id
                }
            }
        }
    }
}

/// Which of the agent's accounts it runs on: Auto (the first ready one, switching when one hits its limit) or one
/// pinned. Hidden while Core holds no account for the agent.
private struct AccountPicker: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let stores = model.stores
        let accounts = model.draft.accounts(in: stores)
        if !accounts.isEmpty {
            let pinned = model.draft.loginID(in: stores)
            CoreQuietPicker(
                symbol: "person.crop.circle", title: model.draft.accountTitle(in: stores),
                help: "Pick the account it runs on"
            ) {
                [
                    CoreDropdownItem("Auto (by priority)", id: "auto", checked: pinned == nil) {
                        model.draft.account = ""
                    }
                ]
                    + accounts.map { login in
                        CoreDropdownItem(
                            login.label, id: login.id, checked: login.id == pinned,
                            note: login.state == .ready ? nil : login.state == .limited ? "Limit reached" : "Expired"
                        ) { model.draft.account = login.id }
                    }
            }
        }
    }
}

/// How much it may do before it asks: the chosen agent's own modes. Hidden when its machine hasn't said.
private struct ModePicker: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let modes = model.draft.modes(in: model.stores)
        if let first = modes.first {
            let current = modes.first { $0.id == model.draft.startMode(in: model.stores) } ?? first
            CoreQuietPicker(
                symbol: ModeSymbol.of(current.id), title: current.name, help: "Pick how much it may do before it asks"
            ) {
                modes.map { mode in
                    CoreDropdownItem(
                        mode.name, id: mode.id, symbol: ModeSymbol.of(mode.id), checked: mode.id == current.id
                    ) { model.draft.mode = mode.id }
                }
            }
        }
    }
}

/// The model it starts on, from the ones the agent offers; hidden until its machine reports them.
private struct ModelPicker: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let models = model.draft.models(in: model.stores)
        if let first = models.first, models.count > 1 {
            let current = models.first { $0.id == model.draft.startModel(in: model.stores) } ?? first
            CoreQuietPicker(symbol: "cpu", title: current.name, help: "Pick the model it answers with") {
                models.map { choice in
                    CoreDropdownItem(choice.name, id: choice.id, checked: choice.id == current.id) {
                        model.draft.model = choice.id
                    }
                }
            }
        }
    }
}

/// The three sessions changed last that aren't done: one click opens it again.
private struct PickUp: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let recent = model.stores.sessions.records.filter { !$0.state.isOver }.prefix(3)
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Pick up where you left off").coreFont(size: MacTextSize.detail, weight: .semibold)
                    .foregroundStyle(GlassInk.secondary)
                    .padding(.horizontal, Space.s3)
                    .padding(.bottom, Space.s1)
                ForEach(Array(recent)) { session in
                    PickUpRow(session: session, project: model.projectName(session.projectId)) {
                        model.show(session.id)
                    }
                }
            }
        }
    }
}

private struct PickUpRow: View {
    let session: Session
    let project: String?
    let action: () -> Void
    @State private var hover = false
    @Environment(\.corePalette) private var palette

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s3) {
                StatusDot(color: palette.tone(session.state.tone))
                Text(session.title).coreFont(size: MacTextSize.body, weight: .semibold)
                    .foregroundStyle(GlassInk.primary)
                Text([project, session.state.label].compactMap { $0 }.joined(separator: " · "))
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                Spacer(minLength: Space.s2)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(SessionRow.ago(session.updatedAt, now: context.date))
                        .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, Space.s3)
            .frame(height: MacSize.controlLg)
            .background(hover ? GlassInk.dimHover : .clear, in: coreShape(Radius.control))
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Open “\(session.title)”")
    }
}
