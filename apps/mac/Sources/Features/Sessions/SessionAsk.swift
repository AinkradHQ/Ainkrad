import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// The tallest a plan to approve or an edit grows inside the ask before it scrolls; an edit opened to read whole.
private let askPlanHeight: CGFloat = 320
private let askDiffHeight: CGFloat = 180
private let askDiffOpenHeight: CGFloat = 480
/// An edit of more lines than fit in `askDiffHeight` offers "Show All".
private let askDiffLines = 10

/// A permission request, docked on the box (the AI Sessions mockup): an icon and a question ("Run a command?"), what it
/// is for, the command, edits or plan itself, then one row of equal buttons, Deny on the left and Allow once on the
/// right. ⌘⏎ allows once, ⇧⌘⌫ denies (plain ⌘⌫ stays a text edit in the box). The agent's own words for each choice
/// stay in the button's tooltip.
struct AskDock: View {
    let ask: SessionTimeline.Ask
    /// The project's name, for "Always in <project>".
    let project: String?
    /// What Ainkrad's rules would answer, when they say (`DecisionWords.pick`).
    var pick: CoreDecision?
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
        ForEach(ordered, id: \.id) { option in
            let role = Role(option.kind)
            Button {
                Task {
                    let taken = await model.answer(ask.id, option: option.id)
                    // "Always" on a plan also changes the session's mode: say so rather than switch silently.
                    if taken, ask.plan != nil, role == .allowAlways {
                        model.showToast(ToastItem("Approved the plan. From now on: \(option.name)"))
                    }
                }
            } label: {
                Text(useShort ? short(option, role) : title(option, role)).lineLimit(1).fixedSize()
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CoreButtonStyle(role == .allowOnce ? .prominent : .secondary, size: .large))
            .modifier(AskKey(role: role))
            .help(option.name)
        }
    }

    @ViewBuilder private var content: some View {
        if let plan = ask.plan, !plan.isEmpty {
            // The plan to approve: read it here, approve below, or say what to change in the box.
            ScrollView {
                CoreMarkdown(plan).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.s3)
            }
            .frame(maxHeight: askPlanHeight)
            .fixedSize(horizontal: false, vertical: true)
            .coreWell(radius: Radius.control)
        }
        if let command = ask.command {
            HStack(alignment: .top, spacing: Space.s2) {
                Text(command).coreFont(size: MacTextSize.detail, design: .monospaced)
                    .foregroundStyle(GlassInk.primary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
        if ask.kind == .switchMode { return "To change it, say what to change in the box and send: it plans again." }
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
        case .allowAlways: project.map { "Always in \($0)" } ?? "Always allow"
        case .rejectOnce: "Deny"
        case .rejectAlways: "Always deny"
        case .other: option.name
        }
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
