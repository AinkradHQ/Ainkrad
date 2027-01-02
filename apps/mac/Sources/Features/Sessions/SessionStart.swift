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
                            AttachmentStrip(attachments: model.draft.attachments) { model.detach($0) }
                        }
                        CorePromptBox(
                            "Describe the task…", text: $model.draft.prompt.edited, minHeight: Self.boxHeight,
                            busy: model.sending, sendKey: sendKey, focus: $typing,
                            attached: !model.draft.attachments.isEmpty, paste: model.paste,
                            send: { Task { await model.start() } }
                        ) {
                            AgentPicker()
                            AttachButton()
                            AccountPicker()
                            ModePicker()
                            ModelPicker()
                        }
                        // Core takes a few seconds to pick a machine and start. The page looked unsent meanwhile, its
                        // box and Send live, while the list already showed the session (2027-01-01 walk).
                        .disabled(model.sending)
                        if model.sending {
                            HStack(spacing: Space.s2) {
                                ProgressView().controlSize(.mini)
                                Text("Sent. Starting your AI Session…")
                            }
                            .coreFont(size: MacTextSize.detail)
                            .foregroundStyle(GlassInk.tertiary)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    if !first { PickUp() }
                }
                .frame(maxWidth: Self.width)
                .padding(.horizontal, Space.s6)
                .padding(.vertical, Space.s8)
                .frame(maxWidth: .infinity)
            }
            .onDrop(of: [.fileURL, .image], isTargeted: nil, perform: model.take)
            .scrollIndicators(.never)
            .defaultScrollAnchor(.center)
        }
        .onChange(of: model.focusRequest, initial: true) { typing = true }
    }
}

/// "Orbit ▾ starting from main ▾ on studio-mac ▾ · online": where the next session runs, each part a dropdown.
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
            // From the default branch the agent makes its own branches; on a picked one it goes on with that.
            Text("starting from").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
            StartBranchPicker(project: project)
            Text("on").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
            CoreQuietPicker(
                symbol: "server.rack", title: pinned?.name ?? (runner == nil ? "No machine" : "Any machine"),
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
            } else if let free = stores.slots(of: stores.runners.records.filter(\.online)) {
                Text("· \(free)").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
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
        return ready.isEmpty ? "No agent ready" : stores.slots(of: [runner])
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
        CoreQuietPicker(symbol: "sparkle", mark: current, label: "Agent", title: name, help: "Pick the agent") {
            agents.map { agent in
                CoreDropdownItem(
                    agent.name, id: agent.id, checked: agent.id == current,
                    note: agent.asks == false ? "Runs without asking" : nil
                ) {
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
                symbol: "person.crop.circle", label: "Account", title: model.draft.accountTitle(in: stores),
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

/// How much it may do before it asks: the chosen agent's own modes. One without modes says whether it asks
/// (`AskingLabel`).
private struct ModePicker: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let modes = model.draft.modes(in: model.stores).map { MenuChoice(id: $0.id, name: $0.name) }
        if let first = modes.first {
            let current = modes.first { $0.id == model.draft.startMode(in: model.stores) } ?? first
            CoreQuietPicker(
                symbol: ModeSymbol.of(current.id), label: "Mode", title: ModeMenu.title(current, among: modes),
                help: "Pick how much it may do before it asks"
            ) {
                ModeMenu.items(modes, current: current.id) { model.draft.mode = $0 }
            }
        } else {
            let stores = model.stores
            let agent = model.draft.agent(in: stores)
            AskingLabel(asks: model.draft.agents(in: stores).first { $0.id == agent }?.asks)
        }
    }
}

/// The model it starts on: Auto, or one of those the agent offers; hidden until its machine reports them.
private struct ModelPicker: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let models = model.draft.models(in: model.stores).map { MenuChoice(id: $0.id, name: $0.name) }
        if models.count > 1 {
            let current = models.first { $0.id == model.draft.startModel(in: model.stores) }
            CoreQuietPicker(
                symbol: "cpu", label: "Model",
                title: current.map { ModelMenu.title($0.name) } ?? ModelChoice.standard.title,
                help: "Pick the model it answers with"
            ) {
                [
                    CoreDropdownItem(
                        ModelChoice.standard.title, id: "auto", checked: current == nil, note: ModelChoice.autoNote
                    ) { model.draft.model = "" }
                ]
                    + ModelMenu.rows(models, auto: true, keeping: current?.id).map { row in
                        CoreDropdownItem(
                            row.title, id: row.id, checked: row.id == current?.id, note: row.note, apart: row.apart
                        ) { model.draft.model = row.id }
                    }
            }
        }
    }
}

/// The three sessions changed last that aren't done or put away: one click opens it again.
private struct PickUp: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let recent = model.stores.sessions.records.filter { !$0.state.isOver && $0.archived != true }.prefix(3)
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
                StatusDot(color: palette.tone(session.phase.tone))
                Text(session.title).coreFont(size: MacTextSize.body, weight: .semibold)
                    .foregroundStyle(GlassInk.primary)
                Text([project, session.phaseLabel].compactMap { $0 }.joined(separator: " · "))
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
