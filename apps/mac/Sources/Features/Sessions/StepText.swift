import AinkradKit
import AinkradUI
import SwiftUI

/// The words and symbol for a step, shared by the thread, the ask and the side panel.
enum StepText {
    /// What a command printed, without the Markdown fence some agents wrap it in; nil when it printed nothing.
    static func output(_ step: SessionTimeline.Step) -> String? {
        guard var lines = step.output?.components(separatedBy: "\n") else { return nil }
        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        if lines.first?.hasPrefix("```") == true, lines.count >= 2, lines.last?.hasPrefix("```") == true {
            lines = Array(lines.dropFirst().dropLast())
        }
        let text = lines.joined(separator: "\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// The agent's title, or the kind's verb and the first path when it sent none.
    static func title(_ step: SessionTimeline.Step) -> String {
        step.title.isEmpty ? [verb(step.kind), step.paths.first].compactMap { $0 }.joined(separator: " ") : step.title
    }

    /// The size of edits: added and removed lines, summed.
    static func counts(_ diffs: [SessionTimeline.FileDiff]) -> (added: Int, removed: Int) {
        DiffLine.total(diffs.map { DiffLine.counts(DiffLine.lines(old: $0.oldText, new: $0.newText)) })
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
            let total = counts(step.diffs)
            return "+\(total.added) −\(total.removed)"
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
