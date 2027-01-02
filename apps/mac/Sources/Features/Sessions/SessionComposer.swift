import AinkradKit
import AinkradUI
import SwiftUI

/// The plan strip's bar, and the footer's context bar.
private let planMeterWidth: CGFloat = 64
private let contextMeterWidth: CGFloat = 40
/// A suggestion row's top and bottom padding.
private let suggestionPadding: CGFloat = Space.s1 + 2

/// The box under the conversation, and what sits on it: what it asks you (so the answer is under your hands), its plan's
/// progress, the follow-ups waiting to be read, and a footer with the branch, how full the context is and the cost.
struct SessionComposer: View {
    let session: Session
    @Environment(SessionsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @Environment(\.appWindow) private var window
    @FocusState private var focused: Bool
    /// Settings → AI Sessions → Send with.
    @AppStorage(Prefs.sendKey) private var sendKey: CoreSendKey

    var body: some View {
        @Bindable var model = model
        let timeline = model.stores.histories[session.id]
        let running = session.state.isRunning || session.state == .asking
        VStack(alignment: .leading, spacing: Space.s2) {
            // Your message's own line says it is starting; this notice is for a machine that's away, or another Mac.
            if session.state == .starting, let decision = model.stores.holding(session.id) {
                HeldCard(decision: decision, title: session.title)
            } else if session.state == .starting,
                model.stores.runners[session.runnerId]?.online != true || model.waiting(session.id).isEmpty
            {
                StartingNotice(runner: model.stores.runners[session.runnerId], since: session.createdAt)
            }
            if let problem = model.problem {
                CoreNotice(symbol: "exclamationmark.triangle", title: problem, tone: .critical)
            }
            // While it works or asks: an agent that never ticks its own steps left "Plan · 0 of 2" under a finished turn
            // (2026-12-27 live pass). The Plan tab keeps the plan.
            if running, let plan = timeline?.plan, !plan.isEmpty, plan.contains(where: { $0.status != .completed }) {
                PlanStrip(plan: plan)
            }
            if let ask = openAsk(timeline) {
                AskDock(
                    ask: ask, project: model.stores.projects[session.projectId]?.name,
                    pick: DecisionWords.pick(for: session.id, command: ask.command, in: model.stores.decisions.records),
                    acceptEdits: model.stores.modes(of: session, timeline).first { ModeKind($0.id) == .edit }?.id,
                    takesKeys: shell.answersKeys(window), writing: focused || !model.reply.isEmpty
                )
                // Nothing the card remembers carries over to another request.
                .id(SessionsModel.askKey(session.id, ask.id))
            }
            let attached = model.attachments[session.id] ?? []
            if !attached.isEmpty {
                AttachmentStrip(attachments: attached) { model.detach($0) }
            }
            CommandSuggestions(
                text: $model.reply, commands: timeline?.commands ?? [], files: model.files[session.id] ?? [])
            CorePromptBox(
                running ? "Send a follow-up… it's read after the current step" : "Reply…", text: $model.editedReply,
                busy: model.sending, sendKey: sendKey, focus: $focused, attached: !attached.isEmpty,
                paste: model.paste, send: { Task { await model.sendReply() } }
            ) {
                // Each picker says what it is and its value ("Mode Manual"); the labels go first when the row gets tight,
                // and a narrow pane keeps only the symbols and the mode's name (hover names the rest): it cut every name
                // to "Clau…".
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) { tools(timeline, .labelled) }.fixedSize()
                    HStack(spacing: Space.s2) { tools(timeline, .plain) }.fixedSize()
                    HStack(spacing: Space.s2) { tools(timeline, .symbols) }
                }
            } trailing: {
                if running {
                    Button {
                        Task { await model.stop() }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .medium))
                    // Its own size before the pickers': in a narrow pane "Stop" wrapped to "Sto/p" (2026-12-25 walk).
                    .fixedSize()
                    .layoutPriority(1)
                    .keyboardShortcut(".", modifiers: .command)
                    .help("Stop what it's doing (⌘.)")
                }
            }
            ComposerFooter(session: session, usage: timeline?.usage)
        }
        .frame(maxWidth: SessionStart.width)
        .padding(.horizontal, Space.s6)
        .padding(.bottom, Space.s4)
        .frame(maxWidth: .infinity)
        .animation(Motion.out(Motion.ui), value: openAsk(timeline)?.id)
        .onChange(of: model.focusRequest) { _, _ in focused = true }
        .onDrop(of: [.fileURL, .image], isTargeted: nil, perform: model.take)
        // The file list loads the first time an "@" is typed.
        .onChange(of: CommandSuggestions.mention(in: model.reply) != nil) { _, mentioning in
            if mentioning { Task { await model.loadFiles(session.id) } }
        }
        .onKeyPress(.tab) {
            let options = CommandSuggestions.options(
                model.reply, commands: timeline?.commands ?? [], files: model.files[session.id] ?? [])
            guard let first = options.first else { return .ignored }
            model.reply = first.insert
            return .handled
        }
    }

    /// The agent, Attach and the agent's settings, as much of each as `fold` leaves.
    @ViewBuilder private func tools(_ timeline: SessionTimeline?, _ fold: ToolFold) -> some View {
        let agent = model.agentName(session)
        let compact = fold == .symbols
        if compact {
            Image(systemName: "sparkle").coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                .padding(.horizontal, Space.s2).help(agent)
        } else {
            CoreToolLabel(symbol: "sparkle", title: agent)
        }
        AttachButton()
        SessionModeMenu(session: session, timeline: timeline, fold: fold)
        if let option = timeline?.setting("model") {
            let models = option.options.map(MenuChoice.init)
            SettingMenu(
                session: session, option: option, rows: ModelMenu.rows(models, auto: false), symbol: "cpu",
                label: "Model",
                help: session.modelAuto == true
                    ? "On Auto: \(ModelChoice.autoNote). Picking one keeps it there."
                    : "Pick the model it answers with",
                auto: session.modelAuto == true, fold: fold)
        }
        if let option = timeline?.setting("thought_level") {
            SettingMenu(
                session: session, option: option,
                rows: option.options.map { MenuRow(id: $0.value, title: $0.name, note: $0.description) },
                symbol: "gauge.medium", label: "Effort", help: "Pick how hard it thinks", fold: fold)
        }
    }

    /// The request to show: the open one, until it is answered here.
    private func openAsk(_ timeline: SessionTimeline?) -> SessionTimeline.Ask? {
        guard session.pendingAsk != nil, let ask = timeline?.openAsk,
            !model.answered.contains(SessionsModel.askKey(session.id, ask.id))
        else { return nil }
        return ask
    }
}

/// How much of a picker the tools row has room for: what it is and its value, the value alone, or its symbol.
enum ToolFold {
    case labelled, plain, symbols
}

/// In place of the mode menu for an agent without modes: whether it asks before it acts. Nothing when its machine
/// can't tell. `compact`: the symbol only.
struct AskingLabel: View {
    let asks: Bool?
    var compact = false

    var body: some View {
        if let words = ModeWords.asking(asks) {
            Group {
                if compact {
                    Image(systemName: words.symbol).coreFont(size: MacTextSize.meta)
                        .foregroundStyle(GlassInk.tertiary).padding(.horizontal, Space.s2)
                } else {
                    CoreToolLabel(symbol: words.symbol, title: words.title)
                }
            }
            .help(compact ? "\(words.title). \(words.help)" : words.help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(words.title). \(words.help)")
        }
    }
}

/// The mode, as a menu of the modes the agent offers (`ModeMenu`): from the session once it has said, else from its
/// machine. Its name stays when the row folds to symbols: which mode is on is the one thing to see without opening a
/// menu. An agent without modes gets `AskingLabel`.
private struct SessionModeMenu: View {
    let session: Session
    let timeline: SessionTimeline?
    let fold: ToolFold
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let choices = model.stores.modes(of: session, timeline)
        let current = timeline?.setting("mode")?.currentValue ?? session.mode ?? choices.first?.id
        if choices.isEmpty {
            AskingLabel(asks: model.agentInfo(session)?.asks, compact: fold == .symbols)
        } else {
            let name = ModeMenu.title(
                choices.first { $0.id == current } ?? MenuChoice(id: current ?? "", name: current ?? ""),
                among: choices)
            CoreQuietPicker(
                symbol: ModeSymbol.of(current), label: fold == .labelled ? "Mode" : nil, title: name,
                help: "Mode: \(name). Pick how much it may do before it asks"
            ) {
                ModeMenu.items(choices, current: current, enabled: !session.state.isOver) { mode in
                    Task { await model.setMode(mode) }
                }
            }
        }
    }
}

/// One of the agent's own settings (model, effort) as a menu of the values it offers, in `rows`.
private struct SettingMenu: View {
    let session: Session
    let option: SessionTimeline.ConfigOption
    let rows: [MenuRow]
    let symbol: String
    let label: String
    let help: String
    /// Core picks the value (the model): "Auto · Opus", and an Auto row that is the one in use.
    var auto = false
    let fold: ToolFold
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let value = rows.first { $0.id == option.currentValue }?.title ?? option.current?.name ?? option.name
        let name = auto ? "\(ModelChoice.standard.title) · \(value)" : value
        CoreQuietPicker(
            symbol: symbol, label: fold == .labelled ? label : nil, title: fold == .symbols ? "" : name,
            help: fold == .symbols ? "\(label): \(name). \(help)" : help
        ) {
            let chosen = CoreDropdownItem(
                ModelChoice.standard.title, id: "auto", checked: true, note: ModelChoice.autoNote
            ) {}
            return (auto ? [chosen] : [])
                + rows.map { row in
                    CoreDropdownItem(
                        row.title, id: row.id, enabled: !session.state.isOver,
                        checked: !auto && row.id == option.currentValue, note: row.note, apart: row.apart
                    ) {
                        // The agent takes a setting between steps: while it works the menu and the header stay
                        // as they are until then, which read as a pick that did nothing (2027-01-01 walk).
                        let next = session.state == .working ? "\(label): \(row.title) from the next step" : nil
                        Task { await model.setConfig(option.id, to: row.id, saying: next) }
                    }
                }
        }
    }
}

/// The plan's progress in one line: a bar, "2 of 4", and the step it is on. Opens the plan in the side panel.
private struct PlanStrip: View {
    let plan: [SessionTimeline.PlanEntry]
    @Environment(SessionsModel.self) private var model
    @Environment(\.corePalette) private var palette

    var body: some View {
        let done = plan.count { $0.status == .completed }
        let current = plan.first { $0.status == .inProgress } ?? plan.first { $0.status == .pending }
        Button {
            model.open(.plan)
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: "list.bullet.rectangle").foregroundStyle(GlassInk.tertiary)
                Text("Plan · \(done) of \(plan.count)").foregroundStyle(GlassInk.secondary)
                if let current { Text(current.content).foregroundStyle(GlassInk.primary).lineLimit(1) }
                Spacer(minLength: Space.s2)
                CoreMeter(
                    Double(done) / Double(max(1, plan.count)), label: "Plan progress", tint: palette.tone(.positive),
                    track: GlassInk.well
                )
                .frame(width: planMeterWidth)
            }
            .coreFont(size: MacTextSize.detail)
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Space.s2)
            .coreWell(radius: Radius.control)
        }
        .buttonStyle(CoreQuietPressStyle())
        .help("Show the whole plan")
    }
}

/// Under the box: the branch the work lands on and its base, how full the context is, and what it has cost.
private struct ComposerFooter: View {
    let session: Session
    let usage: SessionTimeline.ContextUsage?
    @Environment(SessionsModel.self) private var model
    /// Settings → AI Sessions → Show tokens and cost.
    @AppStorage(Prefs.showUsage) private var showUsage: Bool
    @Environment(\.corePalette) private var palette

    var body: some View {
        HStack(spacing: Space.s3) {
            let base = model.stores.projects[session.projectId]?.startsFrom
            let line = BranchLine(session: session, base: base)
            CoreToolLabel(symbol: "arrow.triangle.branch", title: line.title)
                .help(line.help)
            Spacer(minLength: Space.s2)
            if let usage {
                let full = usage.nearlyFull
                HStack(spacing: Space.s2) {
                    CoreMeter(
                        usage.fraction, label: "Context used", tint: full ? palette.tone(.caution) : GlassInk.secondary,
                        track: GlassInk.well
                    )
                    .frame(width: contextMeterWidth)
                    Text("Context \(usage.percent)")
                }
                .foregroundStyle(full ? palette.tone(.caution) : GlassInk.tertiary)
                .help("\(usage.used.formatted()) of \(usage.size.formatted()) tokens of context used")
            }
            if showUsage, !model.stores.onPlan(session), let cost = session.usage.costUsd ?? usage?.cost, cost > 0 {
                Text(cost.formatted(.currency(code: "USD"))).foregroundStyle(GlassInk.tertiary)
                    .help("What this AI Session has cost so far")
            }
        }
        .coreFont(size: MacTextSize.meta)
    }
}

/// The footer's branch words: one repo's "feat/x → main · #13", or across repos "2 branches · #13, #2" with each
/// repo's branch in the help (it showed one branch for a two-repo session, and never the pull request).
struct BranchLine {
    let title: String
    let help: String

    init(session: Session, base: String?) {
        func number(_ url: String?) -> String? { url.flatMap(URL.init(string:))?.pullRequestNumber }
        let heads = session.repoHeads
        if heads.count > 1 {
            let numbers = heads.compactMap { number($0.prUrl) }
            title = (["\(heads.count) branches"] + (numbers.isEmpty ? [] : [numbers.joined(separator: ", ")]))
                .joined(separator: " · ")
            help = heads.map { head in
                ["\(head.repo ?? "repo"): \(head.name)", number(head.prUrl)].compactMap { $0 }.joined(separator: " ")
            }.joined(separator: "\n")
        } else if let branch = session.branch {
            let pr = session.pullRequest(branch)?.pullRequestNumber
            // The branch it grew from, when the agent cut it from another than the session started on.
            let target = (session.branches ?? []).first { $0.name == branch }?.base ?? base
            title = [[branch, target].compactMap { $0 }.joined(separator: " → "), pr].compactMap { $0 }
                .joined(separator: " · ")
            help = pr == nil ? "The work lands on this branch, made from its base" : "Its pull request is \(pr ?? "")"
        } else {
            title = "No branch yet"
            help = "The agent makes a branch when it first changes files"
        }
    }
}

/// What the word being typed can become: a `/` command the agent offers, or an `@` file from the session's branch.
/// Click one, or press Tab for the first.
struct CommandSuggestions: View {
    @Binding var text: String
    let commands: [SessionTimeline.AgentCommand]
    var files: [String] = []

    var body: some View {
        let options = Self.options(text, commands: commands, files: files)
        if !options.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(options, id: \.insert) { option in
                    Button {
                        text = option.insert
                    } label: {
                        HStack(spacing: Space.s3) {
                            Text(option.title).coreFont(
                                size: MacTextSize.detail, weight: .semibold, design: .monospaced
                            )
                            .foregroundStyle(GlassInk.primary)
                            .lineLimit(1).truncationMode(.head)
                            Text(option.detail).coreFont(size: MacTextSize.detail)
                                .foregroundStyle(GlassInk.tertiary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Space.s3)
                        .padding(.vertical, suggestionPadding)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CoreQuietPressStyle(hoverFill: true))
                }
            }
            .padding(.vertical, Space.s1)
            .coreWell(radius: Radius.control)
        }
    }

    /// One suggestion: what it shows, and the whole text once taken.
    struct Option: Equatable {
        let title: String
        let detail: String
        let insert: String
    }

    static func options(_ text: String, commands: [SessionTimeline.AgentCommand], files: [String]) -> [Option] {
        let commandOptions = matches(text, in: commands).map {
            Option(title: "/\($0.name)", detail: $0.description, insert: "/\($0.name) ")
        }
        if !commandOptions.isEmpty { return commandOptions }
        guard let typed = mention(in: text) else { return [] }
        let head = text.dropLast(typed.count + 1)
        return fileMatches(String(typed), in: files).map { path in
            // The name, then its folder: a file at the top shows no second copy of its name.
            Option(
                title: (path as NSString).lastPathComponent, detail: (path as NSString).deletingLastPathComponent,
                insert: head + "@" + path + " ")
        }
    }

    /// Up to six commands whose name starts with what follows the "/".
    static func matches(_ text: String, in commands: [SessionTimeline.AgentCommand]) -> [SessionTimeline.AgentCommand] {
        guard text.hasPrefix("/"), !text.contains(" "), !text.contains("\n") else { return [] }
        let typed = text.dropFirst().lowercased()
        return Array(commands.filter { $0.name.lowercased().hasPrefix(typed) }.prefix(6))
    }

    /// What follows an "@" that starts the last word, or nil when the last word isn't a mention.
    static func mention(in text: String) -> Substring? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        if let before = text[..<at].last, !before.isWhitespace { return nil }
        let typed = text[text.index(after: at)...]
        return typed.contains(where: \.isWhitespace) ? nil : typed
    }

    /// Up to eight paths for what was typed: names that start with it first, then paths that contain it.
    static func fileMatches(_ typed: String, in files: [String]) -> [String] {
        let typed = typed.lowercased()
        let named = files.filter { ($0 as NSString).lastPathComponent.lowercased().hasPrefix(typed) }
        let rest = files.filter { $0.lowercased().contains(typed) && !named.contains($0) }
        // The closest name first: "login.ts" before "login.test.ts" for "log".
        let byName = named.sorted {
            ($0 as NSString).lastPathComponent.count < ($1 as NSString).lastPathComponent.count
        }
        return Array((byName + rest).prefix(8))
    }
}

/// While it starts: on a machine that's connected it's a moment (counted, so a slow start shows); on one that isn't,
/// it waits, and says so.
private struct StartingNotice: View {
    let runner: Runner?
    let since: Date

    var body: some View {
        let name = runner?.name ?? "its machine"
        if runner?.online == true {
            CoreTicking { now in
                CoreNotice(
                    symbol: "hourglass",
                    title: "Starting on \(name)… \(CoreFormat.span(Int(now.timeIntervalSince(since))))",
                    text: "The machine is getting the agent ready. The first start can take a minute.")
            }
        } else {
            CoreNotice(
                symbol: "bolt.horizontal", title: "Waiting for \(name) to connect",
                text: "It isn't connected to the Core right now. This AI Session starts as soon as it is.",
                tone: .caution)
        }
    }
}
