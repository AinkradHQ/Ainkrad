import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

private let askDiffHeight: CGFloat = 180
private let askDiffOpenHeight: CGFloat = 480
/// An edit of more lines than fit in `askDiffHeight` offers "Show All".
private let askDiffLines = 10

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
    @Environment(SessionsModel.self) private var model
    @Environment(\.corePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .top, spacing: Space.s3) {
                Image(systemName: symbol).coreFont(size: MacTextSize.body, weight: .medium)
                    .foregroundStyle(GlassInk.secondary)
                    .frame(width: MacSize.controlMd, height: MacSize.controlMd)
                    .background(GlassInk.well, in: coreShape(Radius.control))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(question).coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                    if let detail {
                        Text(detail).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                            .lineLimit(2)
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
        // It comes in softly and leaves at once: fading out, it lay over the steps that followed and neither could
        // be read (2027-01-01 walk).
        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: Space.s2)), removal: .identity))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(question)
    }

    /// Only an edit or a command has a pick to show: Core's rules speak of nothing else, and a plan or a question
    /// is the person's own.
    private var picked: Bool {
        switch ask.kind {
        case .execute, .edit, .delete, .move: true
        default: false
        }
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
                Task { await choice.run() }
            } label: {
                (useShort ? choice.short : choice.title).lineLimit(1).fixedSize().frame(maxWidth: .infinity)
            }
            .buttonStyle(CoreButtonStyle(choice.role == .allowOnce ? .prominent : .secondary, size: .large))
            .modifier(AskKey(role: choice.role))
            .help(choice.help)
        }
        if !more.isEmpty {
            CoreDropdown(
                items: more.map { choice in
                    CoreDropdownItem(choice.menu ?? "", id: choice.id, note: choice.help, apart: choice.apart) {
                        Task { await choice.run() }
                    }
                }
            ) {
                CoreButtonLabel("More", size: .large)
            }
            .help("More ways to approve")
        }
    }

    /// The agent's choices, Deny first and Allow once last. For a command, and for a file change when the agent
    /// has an Accept edits mode, Ainkrad's own "always" stands in for the agent's, whose reach nobody could see.
    private var choices: [AskChoice] {
        if ask.plan != nil { return planChoices }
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
        if changesFiles, let acceptEdits {
            return AskChoice(
                id: "ainkrad.edits", title: Text("Accept edits in this session"), short: Text("Accept edits"),
                help: "Switches this session to Accept edits: no rule is saved", role: .allowAlways
            ) { await model.setMode(acceptEdits) }
        }
        return nil
    }

    /// What one answer covers, where the buttons can't say it all.
    private var scope: String? {
        if let kind = ask.always {
            let place = project ?? "this project"
            return
                "“Always” covers \(kind) with anything after it, in every AI Session of \(place). Nothing else: a "
                + "different command asks again. Take it back in Settings › AI Sessions."
        }
        if !ask.parts.isEmpty {
            return "One approval covers these \(ask.parts.count), once. “Always” is offered for a single command only."
        }
        return nil
    }

    @ViewBuilder private var content: some View {
        // The plan itself is read whole in the side panel, or in place of the conversation: here, how it begins.
        if let plan = ask.plan, !plan.isEmpty, model.panel != .plan { PlanExcerpt(plan: plan) }
        if let command = ask.command {
            HStack(alignment: .top, spacing: Space.s2) {
                if ask.parts.isEmpty {
                    Text(command).coreFont(size: MacTextSize.detail, design: .monospaced)
                        .foregroundStyle(GlassInk.primary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    AskParts(parts: ask.parts)
                }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                .help("Copy the command")
            }
            .padding(Space.s3)
            .coreWell(radius: Radius.control)
        }
        ForEach(Array(ask.diffs.enumerated()), id: \.offset) { _, diff in AskDiff(diff: diff) }
        if ask.diffs.isEmpty, ask.command == nil, !ask.paths.isEmpty {
            Text(ask.paths.joined(separator: ", ")).coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.secondary).lineLimit(2).truncationMode(.middle)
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
        // The agent names the mode in the option's id ("acceptEdits"), or only in its words.
        let kind = [ModeKind(option.id), ModeKind(option.name)].first { $0 != .other } ?? .other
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

/// The commands of a bundle, one per line, those that may change something first: one approval ran a new branch
/// hidden between five reads (2027-01-01 walk).
private struct AskParts: View {
    let parts: [SessionTimeline.AskPart]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.s3, verticalSpacing: Space.s1) {
            ForEach(Array((parts.filter { !$0.reads } + parts.filter(\.reads)).enumerated()), id: \.offset) { _, part in
                GridRow {
                    Text(part.reads ? "Only reads" : "May change")
                        .coreFont(size: MacTextSize.meta, weight: part.reads ? .regular : .semibold)
                        .foregroundStyle(part.reads ? GlassInk.tertiary : GlassInk.primary).fixedSize()
                    Text(part.command).coreFont(size: MacTextSize.detail, design: .monospaced)
                        .foregroundStyle(part.reads ? GlassInk.secondary : GlassInk.primary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One edit of a request: its file once, how much changes, then the lines, wrapped so none is cut at the edge. A
/// long one opens to be read whole: half of a 24-line edit sat in a small box inside the thread (2027-01-01 walk).
private struct AskDiff: View {
    let diff: SessionTimeline.FileDiff
    @State private var open = false

    var body: some View {
        let lines = DiffLine.lines(old: diff.oldText, new: diff.newText)
        HStack(spacing: Space.s2) {
            Text(diff.path).coreFont(size: MacTextSize.meta, weight: .medium).foregroundStyle(GlassInk.secondary)
                .lineLimit(1).truncationMode(.head).help(diff.path)
            let counts = DiffLine.counts(lines)
            Text("+\(counts.added) −\(counts.removed)")
                .coreFont(size: MacTextSize.meta).monospacedDigit().foregroundStyle(GlassInk.tertiary).fixedSize()
            Spacer(minLength: 0)
            if lines.count > askDiffLines {
                Button(open ? "Show Less" : "Show All") { open.toggle() }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .help(open ? "Back to a few lines" : "Show the whole edit")
            }
        }
        CoreDiffView(lines, maxHeight: open ? askDiffOpenHeight : askDiffHeight, wraps: true)
    }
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

    func body(content: Content) -> some View {
        switch role {
        case .allowOnce: content.coreShortcutKey(.return, modifiers: .command, label: "⌘⏎")
        case .rejectOnce: content.coreShortcutKey(.delete, modifiers: [.command, .shift], label: "⇧⌘⌫")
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
