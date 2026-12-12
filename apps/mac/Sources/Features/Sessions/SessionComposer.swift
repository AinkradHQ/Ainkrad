import AinkradKit
import AinkradUI
import SwiftUI

/// The box under the conversation, and what sits on it: what it asks you (so the answer is under your hands), its plan's
/// progress, the follow-ups waiting to be read, and a footer with the branch, how full the context is and the cost.
struct SessionComposer: View {
    let session: Session
    @Environment(SessionsModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        let timeline = model.stores.histories[session.id]
        let running = session.state.isRunning
        VStack(alignment: .leading, spacing: Space.s2) {
            // Your message's own line says it is starting; this notice is for a machine that's away, or another Mac.
            if session.state == .starting,
                model.stores.runners[session.runnerId]?.online != true || model.waiting(session.id).isEmpty
            {
                StartingNotice(runner: model.stores.runners[session.runnerId], since: session.createdAt)
            }
            if let problem = model.problem {
                CoreNotice(symbol: "exclamationmark.triangle", title: problem, tone: .critical)
            }
            if let plan = timeline?.plan, !plan.isEmpty, plan.contains(where: { $0.status != .completed }) {
                PlanStrip(plan: plan)
            }
            if let ask = openAsk(timeline) { AskDock(ask: ask) }
            if let images = model.attachments[session.id], !images.isEmpty {
                AttachmentStrip(images: images) { model.detach($0) }
            }
            CommandSuggestions(
                text: $model.reply, commands: timeline?.commands ?? [], files: model.files[session.id] ?? [])
            CorePromptBox(
                running ? "Send a follow-up… it's read after the current step" : "Reply…", text: $model.reply,
                busy: model.sending, focus: $focused, send: { Task { await model.sendReply() } }
            ) {
                ToolLabel(symbol: "sparkle", title: model.agentName(session))
                CoreIconButton(symbol: "paperclip", label: "Attach images") { model.attach(pickImages()) }
                    .help("Attach images to send with your message, or drop or paste them")
                SessionModeMenu(session: session, option: timeline?.setting("mode"))
                if let option = timeline?.setting("model") {
                    SettingMenu(session: session, option: option, symbol: "cpu", help: "Pick the model it answers with")
                }
                if let option = timeline?.setting("thought_level") {
                    SettingMenu(
                        session: session, option: option, symbol: "gauge.medium", help: "Pick how hard it thinks")
                }
            } trailing: {
                if running {
                    Button {
                        Task { await model.stop() }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .medium))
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
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            ImageAttachment.load(providers) { [model] in model.attach([$0]) }
            return true
        }
        .onPasteCommand(of: [.png, .tiff, .fileURL]) { providers in
            ImageAttachment.load(providers) { [model] in model.attach([$0]) }
        }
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

    private func openAsk(_ timeline: SessionTimeline?) -> SessionTimeline.Ask? {
        guard session.pendingAsk != nil, let items = timeline?.items else { return nil }
        for item in items.reversed() { if case .ask(let ask) = item.content, ask.isOpen { return ask } }
        return nil
    }
}

/// The mode, as a menu of the modes the agent offers: from the session once it has said, else from its machine.
private struct SessionModeMenu: View {
    let session: Session
    let option: SessionTimeline.ConfigOption?
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let offered = model.agentInfo(session)?.modes ?? []
        let choices: [(value: String, name: String)] =
            option?.options.map { ($0.value, $0.name) } ?? offered.map { ($0.id, $0.name) }
        let current = option?.currentValue ?? session.mode ?? choices.first?.value
        let name = choices.first { $0.value == current }?.name ?? current ?? "Default"
        QuietPicker(symbol: ModeSymbol.of(current), title: name, help: "Pick how much it may do before it asks") {
            choices.map { choice in
                CoreDropdownItem(
                    choice.name, id: choice.value, symbol: ModeSymbol.of(choice.value),
                    enabled: !session.state.isOver, checked: choice.value == current
                ) {
                    Task { await model.setMode(choice.value) }
                }
            }
        }
    }
}

/// One of the agent's own settings (model, effort) as a menu of the values it offers.
private struct SettingMenu: View {
    let session: Session
    let option: SessionTimeline.ConfigOption
    let symbol: String
    let help: String
    @Environment(SessionsModel.self) private var model

    var body: some View {
        QuietPicker(symbol: symbol, title: option.current?.name ?? option.name, help: help) {
            option.options.map { choice in
                CoreDropdownItem(
                    choice.name, id: choice.value, enabled: !session.state.isOver,
                    checked: choice.value == option.currentValue, note: choice.description
                ) {
                    Task { await model.setConfig(option.id, to: choice.value) }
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
            withAnimation(Motion.out(Motion.move)) { model.panel = .plan }
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: "list.bullet.rectangle").foregroundStyle(GlassInk.tertiary)
                Text("Plan · \(done) of \(plan.count)").foregroundStyle(GlassInk.secondary)
                if let current { Text(current.content).foregroundStyle(GlassInk.primary).lineLimit(1) }
                Spacer(minLength: Space.s2)
                MeterBar(fraction: Double(done) / Double(max(1, plan.count)), tint: palette.tone(.positive))
                    .frame(width: 64)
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

/// A permission request, docked on the box: what it wants to do, the command or edit itself, and a button per choice.
/// ⌘⏎ takes the first, ⇧⌘⌫ the last (plain ⌘⌫ stays a text edit in the box).
private struct AskDock: View {
    let ask: SessionTimeline.Ask
    @Environment(SessionsModel.self) private var model
    @Environment(\.corePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                Image(systemName: "hand.raised").foregroundStyle(palette.tone(.caution))
                Text(Session.askLine(kind: ask.kind?.rawValue, title: ask.title)).foregroundStyle(GlassInk.primary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .coreFont(size: MacTextSize.body, weight: .semibold)
            if let plan = ask.plan, !plan.isEmpty {
                // The plan to approve: read it here, approve below, or say what to change in the box.
                ScrollView {
                    CoreMarkdown(plan).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Space.s3)
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
                .coreWell(radius: Radius.control)
                Text("To change it, say what to change in the box, then send.")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            }
            if let command = ask.command {
                Text("$ \(command)").coreFont(size: MacTextSize.detail, design: .monospaced)
                    .foregroundStyle(GlassInk.primary).textSelection(.enabled)
                    .padding(Space.s2).frame(maxWidth: .infinity, alignment: .leading)
                    .coreWell(radius: Radius.control)
            }
            ForEach(Array(ask.diffs.enumerated()), id: \.offset) { _, diff in
                Text(diff.path).coreFont(size: MacTextSize.meta, weight: .medium).foregroundStyle(GlassInk.secondary)
                CoreDiffView(DiffLine.lines(old: diff.oldText, new: diff.newText), maxHeight: 180)
            }
            if ask.diffs.isEmpty, ask.command == nil, !ask.paths.isEmpty {
                Text(ask.paths.joined(separator: ", ")).coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.secondary).lineLimit(2).truncationMode(.middle)
            }
            HStack(spacing: Space.s2) {
                ForEach(Array(ask.options.enumerated()), id: \.element.id) { index, option in
                    let first = index == 0
                    let last = index == ask.options.count - 1 && ask.options.count > 1
                    Button {
                        Task { await model.answer(ask.id, option: option.id) }
                    } label: {
                        HStack(spacing: Space.s2) {
                            Text(option.name)
                            if first { CoreKeycap("⌘⏎") } else if last { CoreKeycap("⇧⌘⌫") }
                        }
                    }
                    .buttonStyle(CoreButtonStyle(first ? .prominent : .secondary, size: .medium))
                    .modifier(AskKey(first: first, last: last))
                }
            }
            .disabled(model.sending)
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell(active: true)
        .transition(.opacity.combined(with: .offset(y: Space.s2)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Session.askLine(kind: ask.kind?.rawValue, title: ask.title))
    }
}

private struct AskKey: ViewModifier {
    let first: Bool
    let last: Bool

    func body(content: Content) -> some View {
        if first {
            content.keyboardShortcut(.return, modifiers: .command)
        } else if last {
            content.keyboardShortcut(.delete, modifiers: [.command, .shift])
        } else {
            content
        }
    }
}

/// Under the box: the branch the work lands on and its base, how full the context is, and what it has cost.
private struct ComposerFooter: View {
    let session: Session
    let usage: SessionTimeline.ContextUsage?
    @Environment(SessionsModel.self) private var model
    @Environment(\.corePalette) private var palette

    var body: some View {
        HStack(spacing: Space.s3) {
            let base = model.stores.projects[session.projectId]?.defaultBranch
            ToolLabel(
                symbol: "arrow.triangle.branch",
                title: session.branch.map { [$0, base].compactMap { $0 }.joined(separator: " → ") } ?? "No branch yet"
            )
            .help("The work lands on this branch, made from its base")
            Spacer(minLength: Space.s2)
            if let usage {
                let full = usage.fraction >= 0.8
                HStack(spacing: Space.s2) {
                    MeterBar(fraction: usage.fraction, tint: full ? palette.tone(.caution) : GlassInk.secondary)
                        .frame(width: 40)
                    Text("Context \(Int((usage.fraction * 100).rounded()))%")
                }
                .foregroundStyle(full ? palette.tone(.caution) : GlassInk.tertiary)
                .help("\(usage.used.formatted()) of \(usage.size.formatted()) tokens of context used")
            }
            if let cost = session.usage.costUsd ?? usage?.cost, cost > 0 {
                Text(cost.formatted(.currency(code: "USD"))).foregroundStyle(GlassInk.tertiary)
                    .help("What this AI Session has cost so far")
            }
        }
        .coreFont(size: MacTextSize.meta)
    }
}

/// A thin rounded bar filled to `fraction`.
struct MeterBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                coreShape(2).fill(GlassInk.well)
                coreShape(2).fill(tint).frame(width: g.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: 4)
        .accessibilityValue("\(Int(fraction * 100)) percent")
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
                        .padding(.vertical, Space.s1 + 2)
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
        let before = text[..<at].last
        guard before == nil || before!.isWhitespace else { return nil }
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
            TimelineView(.periodic(from: .now, by: 1)) { context in
                CoreNotice(
                    symbol: "hourglass",
                    title: "Starting on \(name)… \(CoreFormat.span(Int(context.date.timeIntervalSince(since))))",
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

/// A quiet symbol and words in the composer's row.
struct ToolLabel: View {
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: Space.s1 + 2) {
            Image(systemName: symbol).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
            Text(title).coreFont(size: MacTextSize.detail, weight: .medium).foregroundStyle(GlassInk.secondary)
        }
        .lineLimit(1)
        .padding(.horizontal, Space.s2)
    }
}
