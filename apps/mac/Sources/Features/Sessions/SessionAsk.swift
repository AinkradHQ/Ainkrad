import AinkradKit
import AinkradUI
import SwiftUI

/// A permission request, docked on the box (the AI Sessions mockup): an icon and a question ("Run a command?"), what it
/// is for, the command, edits or plan itself, then one row of equal buttons, Deny on the left and Allow once on the
/// right. ⌘⏎ allows once, ⇧⌘⌫ denies (plain ⌘⌫ stays a text edit in the box). The agent's own words for each choice
/// stay in the button's tooltip.
///
/// "Always" says what it covers (2027-01-01 walk: naming only the project didn't, and the next command asked again). A
/// command's is its kind, kept by Core as a rule of the project; an edit's is the session's Accept edits mode; a
/// bundle of commands has none, and names its parts instead.
struct AskDock: View {
    let ask: SessionTimeline.Ask
    /// The project's name, for "Always allow … in <project>".
    let project: String?
    /// What Ainkrad's rules would answer, when they say (`DecisionWords.pick`).
    var pick: CoreDecision?
    /// The mode in which the session's agent edits without asking, when it has one: an edit's "always".
    var acceptEdits: String?
    /// Its window is in front with nothing over it: only then do its keys answer.
    var takesKeys = true
    /// The reply box has the cursor or words: ⌘⏎ is for sending them, never for Allow.
    var writing = false
    @Environment(SessionsModel.self) private var model
    /// When the answers under the pointer and the keys last changed: this request's card came, or its plan was read.
    @State private var changedAt = Date.now

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .top, spacing: Space.s3) {
                Image(systemName: symbol).coreFont(size: MacTextSize.body, weight: .medium)
                    .foregroundStyle(GlassInk.secondary)
                    .frame(width: MacSize.controlMd, height: MacSize.controlMd)
                    .background(GlassInk.well, in: coreShape(Radius.control))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.half) {
                    Text(question).coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                    // Whole: a fetch's address is what gets allowed.
                    if let detail {
                        Text(detail).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            content
            if let pick, picked { PickLine(pick: pick) }
            // Side by side with full titles, then short ones, then one per line: four plan choices were cut to
            // "De…", "Allo…" in a narrow pane (2026-12-26 live pass).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s2) { answers(short: false) }
                HStack(spacing: Space.s2) { answers(short: true) }
                VStack(spacing: Space.s2) { answers(short: false) }
            }
            .disabled(model.sending)
            if let scope {
                Text(scope).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell(active: true)
        .onChange(of: planRead) { changedAt = .now }
        // ⌘⏎ pressed twice to close what lay over the card must not also allow the request behind it.
        .onChange(of: takesKeys) { if takesKeys { changedAt = .now } }
        // It comes in softly and leaves at once: fading out, it lay over the steps that followed and neither could
        // be read (2027-01-01 walk).
        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: Space.s2)), removal: .identity))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(question)
    }

    /// Ainkrad's pick for the request, with its reason. It only says: the person answers.
    private struct PickLine: View {
        let pick: CoreDecision

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                if pick.pick == DecisionWords.allow { CoreChip("Ainkrad’s pick", symbol: "sparkles", compact: true) }
                Text(DecisionWords.pickLine(pick)).coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func answers(short useShort: Bool) -> some View {
        let more = choices.filter { $0.menu != nil }
        ForEach(choices.filter { $0.menu == nil }) { choice in
            Button {
                press(choice)
            } label: {
                (useShort ? choice.short : choice.title).lineLimit(1).fixedSize().frame(maxWidth: .infinity)
            }
            .buttonStyle(CoreButtonStyle(choice.role == .allowOnce ? .prominent : .secondary, size: .large))
            .modifier(
                AskKey(role: choice.role, allows: takesKeys && !writing && ask.saysWhatItDoes, denies: takesKeys)
            )
            .help(choice.help)
        }
        if !more.isEmpty {
            CoreDropdown(
                items: more.map { choice in
                    CoreDropdownItem(choice.menu ?? "", id: choice.id, note: choice.help, apart: choice.apart) {
                        press(choice)
                    }
                }
            ) {
                CoreButtonLabel("More", size: .large)
            }
            .help("More ways to approve")
        }
    }

    private func press(_ choice: AskChoice) {
        guard Settle.passed(since: changedAt) else { return }
        // ⌘⏎ with the cursor in any box or terminal belongs there. Asked now: the cursor moves with no redraw.
        if choice.role == .allowOnce, NSApp.currentEvent?.type == .keyDown, NSApp.keyWindow?.isTyping == true { return }
        Task { await choice.run() }
    }

    private var planRead: Bool { model.readPlans.contains(SessionsModel.askKey(model.selection ?? "", ask.id)) }

    /// The agent's choices, Deny first and Allow once last. For a command, and for a file change when the agent
    /// has an Accept edits mode, Ainkrad's own "always" stands in for the agent's, whose reach nobody could see.
    private var choices: [AskChoice] {
        if ask.kind == .switchMode || ask.plan != nil { return planChoices }
        let ours = ask.kind == .execute || (changesFiles && acceptEdits != nil)
        var list = ordered.filter { !ours || Role($0.kind) != .allowAlways }.map { option in
            let role = Role(option.kind)
            return AskChoice(
                id: option.id, title: Text(title(option, role)), short: Text(short(option, role)), help: option.name,
                role: role
            ) { await model.answer(ask.id, option: option.id) }
        }
        if let always {
            list.insert(always, at: list.firstIndex { $0.role == .allowOnce } ?? list.endIndex)
        }
        return list
    }

    /// Only an edit or a command has a pick to show: Core's rules speak of nothing else, and a plan or a question
    /// is the person's own.
    private var picked: Bool {
        switch ask.kind {
        case .execute, .edit, .delete, .move: true
        default: false
        }
    }

    /// A plan's answers: send it back, approve and accept edits, approve. The modes that ask less sit under More,
    /// bypass last and apart: "Yes, and bypass permissions" was a wide button beside the default (2027-01-01 walk).
    private var planChoices: [AskChoice] {
        let approvals = ordered.filter { [.allowOnce, .allowAlways].contains(Role($0.kind)) }.map { option in
            (option, PlanAnswer(option))
        }
        let back = AskChoice(
            id: "ainkrad.back", title: Text("Send Back…"), short: Text("Send Back…"),
            help: "Puts the cursor in the box: say what to change and send, and it plans again", role: .rejectOnce
        ) { model.focusBox() }
        // Approval is offered only for a plan that is there and was on screen to its end.
        guard let plan = ask.readablePlan else { return [back] }
        // Until then the main button, and ⌘⏎, open it.
        if !PlanExcerpt.isWhole(plan), !planRead {
            let read = AskChoice(
                id: "ainkrad.read", title: Text("Read the Plan"), short: Text("Read the Plan"),
                help: "Opens the whole plan; approving comes after", role: .allowOnce
            ) { model.open(.plan) }
            return [back, read]
        }
        // The bypass answer last, whatever order the agent gave.
        return [back]
            + (approvals.filter { !$0.1.risky } + approvals.filter(\.1.risky)).map { option, plan in
                AskChoice(
                    id: option.id, title: Text(plan.title), short: Text(plan.short), help: plan.help,
                    role: Role(option.kind), menu: plan.more ? plan.title : nil, apart: plan.risky
                ) {
                    let taken = await model.answer(ask.id, option: option.id)
                    // An answer that also changes the session's mode says so rather than switch silently.
                    if taken, let mode = plan.mode {
                        model.showToast(ToastItem("Approved the plan. From now on: \(mode)"))
                    }
                }
            }
    }

    private var changesFiles: Bool { [.edit, .delete, .move].contains(ask.kind) }

    private var always: AskChoice? {
        if let kind = ask.always {
            let place = project.map { " in \($0)" } ?? ""
            return AskChoice(
                id: "ainkrad.always", title: Text("Always allow \(Text(kind).monospaced())\(place)"),
                short: Text("Always"), help: "Saves a rule for this project: \(kind) never asks there again",
                role: .allowAlways
            ) { await model.alwaysAllow(ask) }
        }
        // It allows this request, named by its id, and then sets the mode: a mode change answers nothing.
        if changesFiles, let acceptEdits, let once = ask.options.first(where: { $0.kind == .allowOnce }) {
            return AskChoice(
                id: "ainkrad.edits", title: Text("Accept edits in this session"), short: Text("Accept edits"),
                help: "Allows this, and switches this session to Accept edits: no rule is saved", role: .allowAlways
            ) {
                let session = model.selection
                if await model.answer(ask.id, option: once.id, of: session) {
                    await model.setMode(acceptEdits, of: session)
                }
            }
        }
        return nil
    }

    /// What one answer covers, where the buttons can't say it all.
    private var scope: String? {
        if let kind = ask.always {
            let place = project ?? "this project"
            return
                "“Always” covers \(kind) as written, in every AI Session of \(place): only the number of a pull "
                + "request, issue or run and a message’s words may differ. Any other command asks again. Take it "
                + "back in Settings › AI Sessions."
        }
        if !ask.parts.isEmpty {
            return "One approval covers these \(ask.parts.count), once. “Always” is offered for a single command only."
        }
        return nil
    }

    @ViewBuilder private var content: some View {
        // The plan itself is read whole in the side panel, or in place of the conversation: here, how it begins.
        if let plan = ask.readablePlan, model.panel != .plan { PlanExcerpt(plan: plan) }
        if let command = ask.command {
            // The parts go under the command as written, never in its place: they are reordered and unquoted.
            AskBlock(text: command, help: "Copy the command", parts: ask.parts)
            if let folder = ask.folder {
                Text("In \(folder)").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        ForEach(Array(ask.diffs.enumerated()), id: \.offset) { _, diff in AskDiff(diff: diff) }
        if let input = ask.input { AskBlock(text: input, help: "Copy the arguments") }
        if !ask.saysWhatItDoes {
            Text("The agent didn’t say what this does.").coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.secondary)
        }
        if ask.diffs.isEmpty, ask.command == nil, !ask.paths.isEmpty {
            Text(ask.paths.joined(separator: ", ")).coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The mockup's question for each kind of step.
    private var question: String {
        switch ask.kind {
        case .execute: "Run a command?"
        case .edit: ask.diffs.count > 1 ? "Edit \(ask.diffs.count) files?" : "Edit a file?"
        case .delete: "Delete files?"
        case .move: "Move files?"
        case .fetch: "Open a web page?"
        case .switchMode: "Approve the plan?"
        default: ask.title.isEmpty ? "Allow this step?" : "\(ask.title)?"
        }
    }

    /// What it is for: the step's title when it says more than the command or question already does.
    private var detail: String? {
        if ask.kind == .switchMode {
            return "Nothing changes until you approve. To change it, say what to change in the box and send."
        }
        // A fetch's title is the agent's words: the address it would read is said from its arguments.
        if ask.kind == .fetch { return ask.url }
        let title = ask.title.trimmingCharacters(in: .whitespaces)
        // An edit's file is named once, over its lines: the title said it again ("Edit src/a.ts").
        guard !title.isEmpty, title != ask.command, ask.diffs.isEmpty, ask.kind != nil, ask.kind != .other else {
            return nil
        }
        return title
    }

    private var symbol: String {
        switch ask.kind {
        case .execute: "terminal"
        case .edit, .delete, .move: "pencil"
        case .fetch: "globe"
        case .switchMode: "list.bullet.clipboard"
        default: "hand.raised"
        }
    }

    /// Deny first, then always, then allow once: the main choice sits on the right, as in a Mac dialog.
    private var ordered: [SessionTimeline.AskOption] {
        ask.options.enumerated().sorted { a, b in
            let (ra, rb) = (Role(a.element.kind).order, Role(b.element.kind).order)
            return ra == rb ? a.offset < b.offset : ra < rb
        }
        .map(\.element)
    }

    /// A kind two options share (a plan's "auto-accept edits" and "bypass permissions" are both allow-always) can't
    /// name either button: those keep the agent's own words, else the card showed "Always | Always".
    private func shared(_ role: Role) -> Bool { ask.options.filter { Role($0.kind) == role }.count > 1 }

    private func short(_ option: SessionTimeline.AskOption, _ role: Role) -> String {
        if shared(role) { return option.name }
        return switch role {
        case .allowAlways: "Always"
        case .rejectAlways: "Never"
        default: title(option, role)
        }
    }

    private func title(_ option: SessionTimeline.AskOption, _ role: Role) -> String {
        if shared(role) { return option.name }
        return switch role {
        case .allowOnce: "Allow once"
        // The agent's own "always" (a fetch, a tool of its own) reaches as far as the agent says, in its words.
        case .allowAlways: option.name
        case .rejectOnce: "Deny"
        case .rejectAlways: "Always deny"
        case .other: option.name
        }
    }
}

/// A plan's answer in a plan's words. The agent's own read "Allow once" (a command's wording, for "approve, and ask
/// me before each edit") and "Yes, and bypass permissions" (2027-01-01 walk).
struct PlanAnswer: Equatable {
    let title: String
    let short: String
    let help: String
    /// The mode the session is in from then on, when the answer also switches it.
    var mode: String?
    /// Under "More" rather than a button of its own: it asks less than accepting edits does.
    var more = false
    /// It stops asking at all: last, and apart from the others.
    var risky = false

    init(_ option: SessionTimeline.AskOption) {
        // The agent names the mode in the option's id ("acceptEdits"), or only in its words, where "auto-accept
        // edits" is Accept edits and not Auto.
        let named = ModeKind(option.id)
        let said = ModeKind(option.name)
        let words = option.name.lowercased()
        let edits = said == .auto && words.contains("accept") && words.contains("edit")
        let kind = named != .other ? named : edits ? .edit : said
        switch option.kind {
        case .allowOnce:
            (title, short, help) = ("Approve", "Approve", "Starts on the plan, and asks before each edit and command")
        case .rejectOnce, .rejectAlways:
            (title, short) = ("Send Back", "Send Back")
            help = "Keeps planning. To say what to change, write it in the box and send instead"
        case .allowAlways:
            switch kind {
            case .edit: (title, short) = ("Approve and accept edits", "Accept edits")
            case .auto: (title, short) = ("Approve and use Auto mode", "Auto")
            case .bypass: (title, short) = ("Approve and bypass permissions", "Bypass")
            default: (title, short) = (option.name, option.name)
            }
            (more, risky) = (kind != .edit, kind == .bypass)
            mode = kind.word ?? option.name
            help =
                kind.word.flatMap { word in ModeWords.note(word).map { "Starts on the plan in \(word): \($0)" } }
                ?? option.name
        case nil: (title, short, help) = (option.name, option.name, option.name)
        }
    }
}

/// One of a request's buttons: an option of the agent's, or Ainkrad's own "always".
private struct AskChoice: Identifiable {
    let id: String
    let title: Text
    let short: Text
    let help: String
    let role: Role
    /// Its title in the "More" menu, when it is there rather than a button.
    var menu: String?
    /// Apart from the rest of that menu.
    var apart = false
    let run: @MainActor () async -> Void
}

/// What a choice does, from the agent's option kind.
private enum Role {
    case rejectOnce, rejectAlways, other, allowAlways, allowOnce

    init(_ kind: SessionTimeline.AskOptionKind?) {
        switch kind {
        case .allowOnce: self = .allowOnce
        case .allowAlways: self = .allowAlways
        case .rejectOnce: self = .rejectOnce
        case .rejectAlways: self = .rejectAlways
        case nil: self = .other
        }
    }

    var order: Int {
        switch self {
        case .rejectOnce: 0
        case .rejectAlways: 1
        case .other: 2
        case .allowAlways: 3
        case .allowOnce: 4
        }
    }
}

private struct AskKey: ViewModifier {
    let role: Role
    let allows: Bool
    let denies: Bool

    func body(content: Content) -> some View {
        switch role {
        case .allowOnce where allows: content.coreShortcutKey(.return, modifiers: .command, label: "⌘⏎")
        case .rejectOnce where denies: content.coreShortcutKey(.delete, modifiers: [.command, .shift], label: "⇧⌘⌫")
        default: content
        }
    }
}

extension View {
    /// Runs this button with the key and shows the key on it.
    fileprivate func coreShortcutKey(_ key: KeyEquivalent, modifiers: EventModifiers, label: String) -> some View {
        keyboardShortcut(key, modifiers: modifiers).environment(\.coreKeycap, label)
    }
}

extension SessionTimeline.Ask {
    /// The plan there is to read; nil when there is none or it is blank.
    var readablePlan: String? { plan.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } }

    /// Something of what it would do is on the card. A title alone never is, and neither is the path alone of a file
    /// it would edit.
    var saysWhatItDoes: Bool {
        if kind == .switchMode { return readablePlan != nil }
        return command?.isEmpty == false || !diffs.isEmpty || readablePlan != nil || command == nil && input != nil
            || kind == .fetch && url != nil || kind != .edit && !paths.isEmpty
    }
}
