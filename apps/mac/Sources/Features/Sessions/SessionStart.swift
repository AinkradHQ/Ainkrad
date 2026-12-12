import AinkradKit
import AinkradUI
import SwiftUI

/// The start screen: what shows when no AI Session is open. A heading, where it will run, the box to describe the task,
/// three ideas to start from, and the sessions to pick up again. Typing and Return is all it takes.
struct SessionStart: View {
    @Environment(SessionsModel.self) private var model
    @FocusState private var typing: Bool

    static let width: CGFloat = 720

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
                        if let reason = model.draft.runnerReason(in: model.stores) {
                            Text(reason).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                        }
                        if let runner = model.draft.runner(in: model.stores), !runner.online {
                            CoreNotice(
                                symbol: "bolt.horizontal", title: "\(runner.name) is offline",
                                text: "An AI Session started now waits, and begins when it connects.", tone: .caution)
                        }
                        if let problem = model.problem {
                            CoreNotice(symbol: "exclamationmark.triangle", title: problem, tone: .critical)
                        }
                        CorePromptBox(
                            "Describe the task…", text: $model.draft.text, minHeight: Space.s8 + Space.s4,
                            busy: model.sending, focus: $typing, send: { Task { await model.start() } }
                        ) {
                            AgentPicker()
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
        HStack(spacing: Space.s1) {
            QuietPicker(symbol: "folder", title: project?.name ?? "No project", help: "Pick the project") {
                stores.projects.records.map { item in
                    CoreDropdownItem(item.name, id: item.id, symbol: "folder", checked: item.id == project?.id) {
                        model.draft.project = item.id
                        model.draft.runner = nil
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
            QuietPicker(symbol: "server.rack", title: runner?.name ?? "No machine", help: "Pick the machine") {
                stores.runners.records.map { item in
                    CoreDropdownItem(
                        item.name, id: item.id, symbol: "server.rack", enabled: item.online,
                        checked: item.id == runner?.id, note: item.online ? stores.slots(of: item) : "Offline"
                    ) { model.draft.runner = item.id }
                }
            }
            if let runner {
                Text(runner.online ? "· " + (stores.slots(of: runner) ?? "online") : "· offline")
                    .coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.tertiary)
            }
        }
        .lineLimit(1)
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
        QuietPicker(symbol: "sparkle", title: name, help: "Pick the agent") {
            agents.map { agent in
                CoreDropdownItem(agent.name, id: agent.id, checked: agent.id == current) {
                    model.draft.agent = agent.id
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
            QuietPicker(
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
            QuietPicker(symbol: "cpu", title: current.name, help: "Pick the model it answers with") {
                models.map { choice in
                    CoreDropdownItem(choice.name, id: choice.id, checked: choice.id == current.id) {
                        model.draft.model = choice.id
                    }
                }
            }
        }
    }
}

/// A quiet dropdown inside a sentence or a toolbar: a symbol, its value and a small chevron; a fill only on hover.
struct QuietPicker: View {
    let symbol: String
    let title: String
    let help: String
    let items: () -> [CoreDropdownItem]
    @State private var hover = false

    init(symbol: String, title: String, help: String, items: @escaping () -> [CoreDropdownItem]) {
        self.symbol = symbol
        self.title = title
        self.help = help
        self.items = items
    }

    var body: some View {
        CoreDropdown(items: items()) {
            HStack(spacing: Space.s1 + 2) {
                Image(systemName: symbol).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                Text(title).coreFont(size: MacTextSize.detail, weight: .medium).foregroundStyle(GlassInk.primary)
                Image(systemName: "chevron.down").coreFont(size: MacTextSize.meta - 2, weight: .semibold)
                    .foregroundStyle(GlassInk.tertiary)
            }
            .padding(.horizontal, Space.s2)
            .frame(height: MacSize.controlSm + 2)
            .background(hover ? GlassInk.dimHover : .clear, in: coreShape(Radius.control))
            .contentShape(coreShape(Radius.control))
            .onHover { hover = $0 }
        }
        .help(help)
    }
}

/// The three sessions changed last that aren't done: one click opens it again.
private struct PickUp: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let recent = model.stores.sessions.records.filter { $0.state != .ended }.prefix(3)
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Pick up where you left off").coreFont(size: MacTextSize.detail, weight: .semibold)
                    .foregroundStyle(GlassInk.secondary)
                    .padding(.horizontal, Space.s3)
                    .padding(.bottom, Space.s1)
                ForEach(Array(recent)) { session in
                    PickUpRow(session: session, project: model.projectName(session.projectId)) {
                        model.selection = session.id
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
                coreShape(2).fill(palette.tone(session.state.tone)).frame(width: 8, height: 8)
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
