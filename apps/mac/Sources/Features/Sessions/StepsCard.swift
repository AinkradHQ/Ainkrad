import AinkradKit
import AinkradUI
import SwiftUI

/// A run of steps in one card: "Worked for 1 min 3 s" over a row per step (icon, title, a quiet detail, how it went).
/// A row with something to show (its edits, its command and output) opens in place.
struct StepsCard: View {
    let steps: [SessionTimeline.Step]
    let span: ClosedRange<Date>
    /// A step is still running: the heading counts up.
    let live: Bool
    @State private var open: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            heading
            ForEach(steps, id: \.id) { step in
                StepRow(step: step, open: open.contains(step.id)) {
                    withAnimation(Motion.out(Motion.ui)) {
                        if open.contains(step.id) { open.remove(step.id) } else { open.insert(step.id) }
                    }
                }
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell()
    }

    @ViewBuilder private var heading: some View {
        let counts = steps.flatMap(\.diffs).map { DiffLine.counts(DiffLine.lines(old: $0.oldText, new: $0.newText)) }
        HStack(spacing: Space.s2) {
            if live {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Working for \(CoreFormat.span(Int(context.date.timeIntervalSince(span.lowerBound))))")
                }
            } else {
                Text(
                    span.upperBound.timeIntervalSince(span.lowerBound) >= 1
                        ? "Worked for \(CoreFormat.span(Int(span.upperBound.timeIntervalSince(span.lowerBound))))"
                        : steps.count == 1 ? "1 step" : "\(steps.count) steps")
            }
            Spacer(minLength: Space.s2)
            if !counts.isEmpty {
                CoreDiffCounts(added: counts.map(\.added).reduce(0, +), removed: counts.map(\.removed).reduce(0, +))
            }
        }
        .coreFont(size: MacTextSize.detail, weight: .medium)
        .foregroundStyle(GlassInk.tertiary)
    }
}

private struct StepRow: View {
    let step: SessionTimeline.Step
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Button(action: toggle) {
                HStack(spacing: Space.s3) {
                    Image(systemName: StepText.symbol(step.kind)).coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary).frame(width: 16)
                    Text(StepText.title(step)).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.primary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: Space.s2)
                    if let detail = StepText.detail(step) {
                        Text(detail).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary).lineLimit(1)
                    }
                    StepStatusView(status: step.status)
                    if expandable {
                        Image(systemName: "chevron.right").coreFont(size: MacTextSize.meta, weight: .semibold)
                            .foregroundStyle(GlassInk.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CoreQuietPressStyle())
            .disabled(!expandable)
            .help(expandable ? (open ? "Hide the details" : "Show the details") : step.title)
            if open {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if let command = step.command {
                        Text("$ \(command)").coreFont(size: MacTextSize.meta, design: .monospaced)
                            .foregroundStyle(GlassInk.secondary).textSelection(.enabled)
                    }
                    ForEach(Array(step.diffs.enumerated()), id: \.offset) { _, diff in
                        Text(diff.path).coreFont(size: MacTextSize.meta, weight: .medium)
                            .foregroundStyle(GlassInk.secondary)
                        CoreDiffView(DiffLine.lines(old: diff.oldText, new: diff.newText), maxHeight: 240)
                    }
                    if let output = step.output, !output.isEmpty {
                        CoreDiffView(output.components(separatedBy: "\n").map { DiffLine(.kept, $0) }, maxHeight: 200)
                    }
                }
                .padding(.leading, Space.s3 + 16)
            }
        }
    }

    private var expandable: Bool { step.command != nil || !step.diffs.isEmpty || !(step.output ?? "").isEmpty }
}

/// The words and symbol for a step, shared by the thread, the ask and the side panel.
enum StepText {
    /// The agent's title, or the kind's verb and the first path when it sent none.
    static func title(_ step: SessionTimeline.Step) -> String {
        step.title.isEmpty ? [verb(step.kind), step.paths.first].compactMap { $0 }.joined(separator: " ") : step.title
    }

    static func verb(_ kind: SessionTimeline.StepKind) -> String {
        switch kind {
        case .read: "Read"
        case .edit: "Edited"
        case .delete: "Deleted"
        case .move: "Moved"
        case .search: "Searched"
        case .execute: "Ran a command"
        case .think: "Thought"
        case .fetch: "Read a web page"
        case .switchMode: "Changed mode"
        case .other: "Worked"
        }
    }

    /// A quiet fact on the right of the row: the edit's size, or the file it read.
    static func detail(_ step: SessionTimeline.Step) -> String? {
        if !step.diffs.isEmpty {
            let counts = step.diffs.map { DiffLine.counts(DiffLine.lines(old: $0.oldText, new: $0.newText)) }
            return "+\(counts.map(\.added).reduce(0, +)) −\(counts.map(\.removed).reduce(0, +))"
        }
        if step.paths.count > 1 { return "\(step.paths.count) files" }
        if let path = step.paths.first, !step.title.contains((path as NSString).lastPathComponent) {
            return (path as NSString).lastPathComponent
        }
        return nil
    }

    static func symbol(_ kind: SessionTimeline.StepKind) -> String {
        switch kind {
        case .read: "book"
        case .edit: "pencil"
        case .delete: "trash"
        case .move: "arrow.right.doc.on.clipboard"
        case .search: "magnifyingglass"
        case .execute: "terminal"
        case .think: "brain"
        case .fetch: "globe"
        case .switchMode: "arrow.triangle.swap"
        case .other: "wrench.and.screwdriver"
        }
    }
}

struct StepStatusView: View {
    let status: SessionTimeline.StepStatus
    @Environment(\.corePalette) private var palette

    var body: some View {
        switch status {
        case .pending: Text("Waiting").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
        case .inProgress: ProgressView().controlSize(.mini).accessibilityLabel("Working")
        case .completed:
            Image(systemName: "checkmark").coreFont(size: MacTextSize.meta, weight: .semibold)
                .foregroundStyle(palette.tone(.positive)).accessibilityLabel("Done")
        case .failed:
            Text("Failed").coreFont(size: MacTextSize.detail, weight: .medium).foregroundStyle(palette.tone(.critical))
        }
    }
}
