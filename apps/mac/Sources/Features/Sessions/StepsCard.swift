import AinkradKit
import AinkradUI
import SwiftUI

/// The column a row's symbol sits in, so the titles line up.
private let symbolColumn: CGFloat = 16
/// The tallest an edit's diff and a command's output get before they scroll.
private let diffHeight: CGFloat = 240
private let outputHeight: CGFloat = 200

/// A run of steps in one card: "Worked for 1 min 3 s" over a row per step (icon, title, a quiet detail, how it went).
/// A row with something to show (its edits, its command and output) opens in place.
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

    private var steps: [SessionTimeline.Step] { rows.compactMap(\.step) }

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
            let first = showsAll ? 0 : ThreadBlock.firstShown(rows)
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
                // The step it asks about is in the ask box below, command and all: not here a second time.
                case .step(let step)
                where waitingForYou && step.status == .pending && step.id == steps.last?.id && answers[step.id] == nil:
                    EmptyView()
                case .step(let step):
                    StepRow(
                        step: step, answer: answers[step.id], thought: thought(before: index),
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
        let diffs = steps.flatMap(\.diffs)
        HStack(spacing: Space.s2) {
            if waitingForYou {
                Text("Waiting for you")
            } else if live {
                CoreTicking { now in
                    Text("Working for \(CoreFormat.span(worked(until: now)))")
                }
            } else {
                let count = steps.count == 1 ? "1 step" : "\(steps.count) steps"
                let seconds = worked(until: span.upperBound)
                Text(
                    seconds < 1
                        ? count
                        : "Worked for \(CoreFormat.span(seconds))" + (steps.count > 1 ? " · \(count)" : ""))
            }
            Spacer(minLength: Space.s2)
            if !diffs.isEmpty {
                let total = StepText.counts(diffs)
                // Every edit counts, so a file edited twice counts twice: more than Changes, which shows where the
                // files ended up (+80 here vs +60 there, 2026-12-25 walk).
                CoreDiffCounts(added: total.added, removed: total.removed)
                    .help("Lines these steps edited, each edit counted. Changes shows the files as they are now.")
            }
        }
        .coreFont(size: MacTextSize.detail, weight: .medium)
        .foregroundStyle(GlassInk.tertiary)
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
    /// The user allowed it; an answer without a kind counts as yes.
    fileprivate var allowed: Bool { chosen?.kind.map { $0.rawValue.hasPrefix("allow") } ?? true }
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
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Button(action: toggle) {
                HStack(spacing: Space.s3) {
                    Image(systemName: StepText.symbol(step.kind)).coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary).frame(width: symbolColumn)
                    Text(StepText.title(step)).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.primary)
                        .lineLimit(1).truncationMode(.middle)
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
                        StepStatusView(status: step.status)
                    }
                    if expandable {
                        CoreDisclosureChevron(open: open).foregroundStyle(GlassInk.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CoreQuietPressStyle())
            .disabled(!expandable)
            .help(expandable ? (open ? "Hide the details" : "Show the details") : StepText.title(step))
            if open {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if let thought {
                        Text(thought).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                            .textSelection(.enabled)
                    }
                    if let command = step.command {
                        Text("$ \(command)").coreFont(size: MacTextSize.meta, design: .monospaced)
                            .foregroundStyle(GlassInk.secondary).textSelection(.enabled)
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
        thought != nil || step.command != nil || !step.diffs.isEmpty || StepText.output(step) != nil
    }
}
