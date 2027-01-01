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

    /// The agent's title, or the kind's verb and the file when it sent none, or only its tool's bare name ("read",
    /// "glob": OpenCode's).
    static func title(_ step: SessionTimeline.Step) -> String {
        if let tool = tool(step.title) { return tool }
        // Claude loading one of its own tools before using it (its todo tool, 2026-12-26).
        if step.title == "ToolSearch" { return "Loaded a tool" }
        // Claude Code keeps the plan it writes in a file of its own, under the person's home folder: the row showed
        // that whole path, as if it had written into their files (2027-01-01 walk).
        if step.kind == .edit, step.paths.contains(where: { $0.contains("/.claude/plans/") }) {
            return "Wrote the plan"
        }
        // Antigravity names a file step "File README.md": the kind's verb says more.
        let named = step.title.hasPrefix("File ") && file(step) != nil
        let bare = step.kind != .execute && !step.title.contains(" ") && step.title == step.title.lowercased()
        // A row shows one line: a script's lines read as `a; b`, not just `a` (2026-12-26 live pass).
        guard step.title.isEmpty || bare || named else {
            guard step.kind == .execute, step.title.contains("\n") else { return step.title }
            return step.title.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: "; ")
        }
        if let file = file(step) { return "\(verb(step.kind)) \(file)" }
        return step.kind == .search ? "Searched files" : verb(step.kind)
    }

    /// A tool call ("MCP Tool get_issue" from Antigravity, "mcp__jira__get_issue" from Claude) as a sentence; nil
    /// for any other title. The machine already names its own notes tools.
    private static func tool(_ title: String) -> String? {
        let name: String
        if title.hasPrefix("MCP Tool ") {
            name = String(title.dropFirst("MCP Tool ".count))
        } else if title.hasPrefix("mcp__"), let last = title.components(separatedBy: "__").last, !last.isEmpty {
            name = last
        } else {
            return nil
        }
        return "Used \(name.replacingOccurrences(of: "_", with: " "))"
    }

    /// The file a file step works on, by name. A command's or a search's location is its working folder (an AI
    /// Session's is named for the session), which says nothing.
    private static func file(_ step: SessionTimeline.Step) -> String? {
        switch step.kind {
        case .read, .edit, .delete, .move: step.paths.first.map { ($0 as NSString).lastPathComponent }
        default: nil
        }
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
        guard let file = file(step) else { return nil }
        if step.paths.count > 1 { return "\(step.paths.count) files" }
        return title(step).contains(file) ? nil : file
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
