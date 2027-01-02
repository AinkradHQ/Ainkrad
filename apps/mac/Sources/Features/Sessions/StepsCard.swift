import AinkradKit
import AinkradUI
import SwiftUI

/// The column a row's symbol sits in, so the titles line up.
private let symbolColumn: CGFloat = 16
/// The tallest an edit's diff and a command's output get before they scroll.
private let diffHeight: CGFloat = 240
private let outputHeight: CGFloat = 200

/// A run of steps in one card, a row per step (icon, sentence, a quiet detail, how it went). A finished run folds to
/// one line that says what it did, with its failed steps still in sight. A row with something to show (its edits,
/// what it ran and the output) opens in place.
struct StepsCard: View {
    let rows: [ThreadBlock.Work]
    let span: ClosedRange<Date>
    /// How long of the span it waited for your answers; not counted as work.
    let waited: TimeInterval
    /// It is still working: the heading counts up.
    let live: Bool
    /// It waits for your answer, in the box below.
    let waitingForYou: Bool
    @State private var open: Set<String> = []
    @State private var showsAll = false
    /// You opened the finished run.
    @State private var unfolded = false

    private var steps: [SessionTimeline.Step] { rows.compactMap(\.step) }
    private var finished: Bool { !live && !waitingForYou }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            heading
            // An answer about a step shows on that step's row, not as a second row with the same command.
            let answers = Dictionary(
                rows.compactMap { row -> (String, SessionTimeline.Ask)? in
                    guard case .ask(let ask) = row, let step = ask.stepID else { return nil }
                    return (step, ask)
                }, uniquingKeysWith: { _, last in last })
            let stepIDs = Set(steps.map(\.id))
            let folded = finished && !unfolded
            let failed = ThreadBlock.failed(rows)
            // A finished run opens whole; only the one still at work keeps to its last steps.
            let first = showsAll || finished ? 0 : ThreadBlock.firstShown(rows)
            if first > 0 {
                let hidden = rows[..<first].count { $0.step != nil }
                Button("Show \(hidden) earlier \(hidden == 1 ? "step" : "steps")") {
                    withAnimation(Motion.out(Motion.ui)) { showsAll = true }
                }
                .buttonStyle(CoreQuietPressStyle())
                .coreFont(size: MacTextSize.meta)
                .foregroundStyle(GlassInk.secondary)
            }
            ForEach(Array(rows.enumerated()).dropFirst(first), id: \.offset) { index, row in
                switch row {
                case .ask(let ask) where ask.stepID.map(stepIDs.contains) == true: EmptyView()
                case .thought: EmptyView()
                case .ask where folded: EmptyView()
                case .step(let step) where folded && !failed.contains(step.id): EmptyView()
                // The step it asks about is in the ask box below, command and all: not here a second time.
                case .step(let step)
                where waitingForYou && step.status == .pending && step.id == steps.last?.id && answers[step.id] == nil:
                    EmptyView()
                case .step(let step):
                    StepRow(
                        step: step, answer: answers[step.id], thought: thought(before: index), live: live,
                        open: open.contains(step.id)
                    ) {
                        withAnimation(Motion.out(Motion.ui)) {
                            if open.contains(step.id) { open.remove(step.id) } else { open.insert(step.id) }
                        }
                    }
                case .ask(let ask): AnsweredAskRow(ask: ask)
                }
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell()
    }

    @ViewBuilder private var heading: some View {
        if finished {
            Button {
                unfolded.toggle()
            } label: {
                let line = StepText.folded(rows)
                let seconds = worked(until: span.upperBound)
                HStack(spacing: Space.s2) {
                    CoreDisclosureChevron(open: unfolded).frame(width: symbolColumn)
                    Text(line.summary).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.primary)
                        .lineLimit(1)
                    // On their own, so a narrow window cuts the sentence and not these.
                    ForEach(line.notes, id: \.self) { Text($0).lineLimit(1).fixedSize() }
                    Spacer(minLength: Space.s2)
                    edited
                    if seconds >= 1 { Text(CoreFormat.span(seconds)).lineLimit(1).fixedSize() }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CoreQuietPressStyle())
            .help(unfolded ? "Fold the steps" : "Show the steps")
            .coreFont(size: MacTextSize.detail, weight: .medium)
            .foregroundStyle(GlassInk.tertiary)
        } else {
            HStack(spacing: Space.s2) {
                if waitingForYou {
                    Text("Waiting for you")
                } else {
                    CoreTicking { now in
                        Text("Working for \(CoreFormat.span(worked(until: now)))")
                    }
                }
                Spacer(minLength: Space.s2)
                edited
            }
            .coreFont(size: MacTextSize.detail, weight: .medium)
            .foregroundStyle(GlassInk.tertiary)
        }
    }

    @ViewBuilder private var edited: some View {
        // An edit you declined, or one still waiting, changed no line.
        let diffs = StepText.ran(rows).flatMap(\.diffs)
        if !diffs.isEmpty {
            let total = StepText.counts(diffs)
            // Every edit counts, so a file edited twice counts twice: more than Changes, which shows where the
            // files ended up (+80 here vs +60 there, 2026-12-25 walk).
            CoreDiffCounts(added: total.added, removed: total.removed)
                .help("Lines these steps edited, each edit counted. Changes shows the files as they are now.")
        }
    }
}

extension StepsCard {
    /// What it thought just before the row at `index`.
    fileprivate func thought(before index: Int) -> String? {
        guard index > 0, case .thought(let text) = rows[index - 1] else { return nil }
        return text
    }

    /// Seconds of work from the start until `end`, without the time it waited for you.
    fileprivate func worked(until end: Date) -> Int {
        max(0, Int(end.timeIntervalSince(span.lowerBound) - waited))
    }
}

/// An ask you answered, as a quiet row among the steps: what it wanted and what you said.
private struct AnsweredAskRow: View {
    let ask: SessionTimeline.Ask

    var body: some View {
        let allowed = ask.allowed
        HStack(spacing: Space.s3) {
            Image(systemName: allowed ? "checkmark" : "xmark").coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.tertiary).frame(width: symbolColumn)
            Text(ask.title.isEmpty ? "It asked" : ask.title).coreFont(size: MacTextSize.body)
                .foregroundStyle(GlassInk.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: Space.s2)
            Text(ask.answerLine).coreFont(size: MacTextSize.meta)
                .foregroundStyle(GlassInk.tertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

extension SessionTimeline.Ask {
    /// What you said, as a step's row reads it: then and there, or once and for all as a rule.
    fileprivate var answerLine: String {
        rule != nil ? "Allowed by your rule" : allowed ? "You allowed it" : "You declined"
    }
}

private struct StepRow: View {
    let step: SessionTimeline.Step
    /// Your answer, when it asked before this step.
    var answer: SessionTimeline.Ask?
    /// What it thought before it.
    var thought: String?
    /// Whether its card is still at work.
    let live: Bool
    let open: Bool
    let toggle: () -> Void

    private var sentence: String { StepText.row(step, declined: answer?.allowed == false, live: live) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Button(action: toggle) {
                HStack(spacing: Space.s3) {
                    Image(systemName: StepText.symbol(step.kind)).coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary).frame(width: symbolColumn)
                    // Opened, the sentence reads whole (#34: nothing cut in the middle).
                    Text(sentence).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.primary)
                        .lineLimit(open ? nil : 1).multilineTextAlignment(.leading)
                    Spacer(minLength: Space.s2)
                    if let detail = StepText.detail(step) {
                        Text(detail).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary).lineLimit(1)
                    }
                    if let answer {
                        Text(answer.answerLine).coreFont(size: MacTextSize.meta)
                            .foregroundStyle(GlassInk.tertiary).lineLimit(1).fixedSize()
                    }
                    // Declined, "You declined" says it all: "Waiting" and then a red "Failed" beside it read as a fault.
                    if answer?.allowed != false {
                        StepStatusView(status: step.status, live: live)
                    }
                    if expandable {
                        CoreDisclosureChevron(open: open).foregroundStyle(GlassInk.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CoreQuietPressStyle())
            .disabled(!expandable)
            .help(expandable ? (open ? "Hide the details" : "Show the details") : sentence)
            if open {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if let thought {
                        Text(thought).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                            .textSelection(.enabled)
                    }
                    if let raw = StepText.raw(step) {
                        Text("What it ran").coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                        HStack(alignment: .top, spacing: Space.s2) {
                            CoreDiffView(
                                raw.components(separatedBy: .newlines).map { DiffLine(.kept, $0) },
                                maxHeight: outputHeight, wraps: true)
                            CoreIconButton(symbol: "doc.on.doc", label: "Copy the Command") { CoreClipboard.copy(raw) }
                                .help("Copy what it ran")
                        }
                    }
                    ForEach(Array(step.diffs.enumerated()), id: \.offset) { _, diff in
                        Text(diff.path).coreFont(size: MacTextSize.meta, weight: .medium)
                            .foregroundStyle(GlassInk.secondary)
                        CoreDiffView(DiffLine.lines(old: diff.oldText, new: diff.newText), maxHeight: diffHeight)
                    }
                    if let output = StepText.output(step) {
                        CoreDiffView(
                            output.components(separatedBy: "\n").map { DiffLine(.kept, $0) }, maxHeight: outputHeight)
                    }
                }
                .padding(.leading, Space.s3 + symbolColumn)
            }
        }
    }

    private var expandable: Bool {
        thought != nil || StepText.raw(step) != nil || !step.diffs.isEmpty || StepText.output(step) != nil
    }
}
