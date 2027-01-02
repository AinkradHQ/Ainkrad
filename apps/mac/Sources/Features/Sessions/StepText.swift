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

    /// The step in one plain sentence, for every agent: what the command or the file says, else its title. A command's
    /// sentence is never the agent's own description. The thread and Projects both show this.
    static func title(_ step: SessionTimeline.Step) -> String {
        if let tool = tool(step.title) { return tool }
        // Claude Code keeps the plan it writes in a file of its own, under the person's home folder: the row showed
        // that whole path, as if it had written into their files (2027-01-01 walk).
        if step.kind == .edit, step.paths.contains(where: { $0.contains("/.claude/plans/") }) {
            return "Wrote the plan"
        }
        if step.kind == .other, let said = ownTool(step) { return said }
        // Antigravity names a file step "File README.md": the kind's verb says more.
        let named = step.title.hasPrefix("File ") && file(step) != nil
        // A tool's own name, `read` or `NotebookEdit`, says less than the kind and the file.
        let bare =
            !step.title.contains(" ") && step.title == step.title.lowercased()
            || step.kind != .execute && step.title.wholeMatch(of: toolName) != nil
        switch step.kind {
        case .execute:
            return reading(step)?.sentence ?? verb(.execute)
        case .edit:
            if let file = file(step) { return "Changed \(file)" }
            return step.title.isEmpty || bare ? "Changed a file" : step.title
        case .read:
            // Claude Code calls it "Read File" until it says which.
            if step.title.isEmpty || bare || named || step.title == "Read File" {
                return "Read \(file(step) ?? "a file")"
            }
        case .search:
            if step.title.isEmpty || bare { return "Searched files" }
            // Claude Code titles its searches as commands: `grep "name" src`, "Find `**/*.ts`".
            if step.title.hasPrefix("Find ") { return "Looked for files" }
            let command = step.title.hasPrefix("grep ") || step.title.hasPrefix("rg ")
            return CommandReading.of(step.title)?.sentence ?? (command ? "Searched the code" : step.title)
        case .fetch:
            if step.title.contains("://") { return "Read a web page" }
            if step.title.hasPrefix("\"") { return "Searched the web" }
        default: break
        }
        guard step.title.isEmpty || bare || named else { return step.title }
        if let file = file(step) { return "\(verb(step.kind)) \(file)" }
        return verb(step.kind)
    }

    /// A row's sentence. A step that still waits, or that you declined, did not happen, so it never reads as done:
    /// "Wants to change README.md", "Wanted to change README.md". One still running reads in the present: "Running
    /// the tests" (2027-01-02 walk). `live` is whether its session still runs: one cut off mid-step is finished.
    static func row(_ step: SessionTimeline.Step, declined: Bool = false, live: Bool = true) -> String {
        let done = title(step)
        if live, step.status == .inProgress, !declined { return running(done) }
        guard declined || step.status == .pending, done != "Wrote the plan" else { return done }
        let lead = declined ? "Wanted to" : "Wants to"
        switch step.kind {
        case .edit: return "\(lead) change \(file(step) ?? "a file")"
        case .delete: return "\(lead) delete \(file(step) ?? "a file")"
        case .move: return "\(lead) move \(file(step) ?? "a file")"
        case .execute:
            let lines = step.command?.split(whereSeparator: \.isNewline) ?? []
            guard let first = lines.first else { return "\(lead) run a command" }
            let line = first.count > 60 ? first.prefix(59) + "…" : String(first)
            // More lines follow: "ls" alone hid the `rm` under it.
            return "\(lead) run \(line)\(lines.count > 1 && !line.hasSuffix("…") ? "…" : "")"
        default: return done
        }
    }

    /// A finished sentence in the present. Ours all start with one of these verbs; an agent's own words that start
    /// with another stay as they are.
    private static func running(_ done: String) -> String {
        guard let verb = done.split(separator: " ").first, let now = present[String(verb)] else { return done }
        return now + done.dropFirst(verb.count)
    }

    private static let present = [
        "Built": "Building", "Changed": "Changing", "Checked": "Checking", "Committed": "Committing",
        "Counted": "Counting", "Deleted": "Deleting", "Edited": "Editing", "Fetched": "Fetching",
        "Formatted": "Formatting", "Installed": "Installing", "Listed": "Listing", "Loaded": "Loading",
        "Looked": "Looking", "Moved": "Moving", "Opened": "Opening", "Pulled": "Pulling", "Pushed": "Pushing",
        "Ran": "Running", "Read": "Reading", "Searched": "Searching", "Sent": "Sending", "Staged": "Staging",
        "Stopped": "Stopping", "Thought": "Thinking", "Used": "Using", "Worked": "Working", "Wrote": "Writing",
    ]

    /// What a command step does, read from its words; nil for another kind, or when they don't tell.
    static func reading(_ step: SessionTimeline.Step) -> CommandReading? {
        step.kind == .execute ? CommandReading.of(step.command ?? step.title) : nil
    }

    /// What the agent really ran or called, whole: a command, or a tool's name over its arguments.
    static func raw(_ step: SessionTimeline.Step) -> String? {
        if let command = step.command { return command }
        // An edit's arguments hold the whole file, which its diff already shows.
        if !step.diffs.isEmpty {
            return ([step.title] + step.diffs.map(\.path)).filter { !$0.isEmpty }.joined(separator: "\n")
        }
        if let input = step.input { return step.title.isEmpty ? input : "\(step.title)\n\(input)" }
        guard !step.title.isEmpty, step.title != title(step) else { return nil }
        // A bare tool name ("read") says nothing without the file it worked on.
        guard !step.title.contains(" "), let path = step.paths.first else { return step.title }
        return "\(step.title) \(path)"
    }

    private static func purpose(_ step: SessionTimeline.Step) -> String? {
        let line = step.purpose?.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces)
        guard let line, !line.isEmpty else { return nil }
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    /// An agent's own tool, which titles its step with its name ("ScheduleWakeup", #110).
    private static func ownTool(_ step: SessionTimeline.Step) -> String? {
        switch step.title {
        // Claude loading one of its own tools before using it (its todo tool, 2026-12-26).
        case "ToolSearch": "Loaded a tool"
        case "ScheduleWakeup": purpose(step) ?? "Waiting before it goes on"
        case "TaskOutput": "Checked a background task"
        case "TaskStop", "KillShell": "Stopped a background task"
        case "SendMessage": "Sent a message"
        case "Skill": "Used a skill"
        // Any other name written as one word, like `EnterWorktree` or `Monitor`.
        default: step.title.wholeMatch(of: #/[A-Z][A-Za-z0-9]*/#) == nil ? nil : "Used a tool"
        }
    }

    /// `NotebookEdit`, or a one-word tool of Claude Code's. Each part takes one kind of letter first, so it matches
    /// in linear time.
    private static var toolName: Regex<Substring> { #/[A-Z][a-z0-9]+[A-Z][A-Za-z0-9]*|Read|Write|Edit|Grep|Glob/# }

    /// A finished run's one line, and what beside it did not go through. It never claims a step you declined or one
    /// that never ran.
    static func folded(_ rows: [ThreadBlock.Work]) -> (summary: String, notes: [String]) {
        let asks = rows.compactMap { if case .ask(let ask) = $0 { ask } else { nil } }
        let declined = asks.filter { !$0.allowed }
        let failed = ThreadBlock.failed(rows).count
        var notes: [String] = []
        if !declined.isEmpty { notes.append("\(declined.count) declined") }
        if failed > 0 { notes.append("\(failed) failed") }
        if rows.allSatisfy({ $0.step == nil }) {
            return (asks.count == 1 ? "You answered a request" : "You answered \(asks.count) requests", notes)
        }
        let ran = ran(rows)
        if ran.isEmpty { return (notes.isEmpty ? "Nothing ran" : "", notes) }
        return (summary(ran), notes)
    }

    /// The steps that really ran: not one still waiting, nor one you declined.
    static func ran(_ rows: [ThreadBlock.Work]) -> [SessionTimeline.Step] {
        let refused = Set(
            rows.compactMap { row -> String? in
                if case .ask(let ask) = row, !ask.allowed { ask.stepID } else { nil }
            })
        return rows.compactMap(\.step).filter { $0.status != .pending && !refused.contains($0.id) }
    }

    /// A finished run in one line: "Read 3 files, searched, changed login.ts and ran the tests".
    static func summary(_ steps: [SessionTimeline.Step]) -> String {
        if steps.count == 1, let only = steps.first { return title(only) }
        // Each part once, in the order it first came, with the files or steps behind it.
        var parts: [(key: String, members: Set<String>, count: Int)] = []
        func add(_ key: String, _ members: [String]) {
            if let index = parts.firstIndex(where: { $0.key == key }) {
                // One file however it is written: `src/a.ts` in a command, its full path from a file step.
                for member in members
                where !parts[index].members.contains(where: {
                    $0 == member || $0.hasSuffix("/\(member)") || member.hasSuffix("/\($0)")
                }) {
                    parts[index].members.insert(member)
                }
                parts[index].count += 1
            } else {
                parts.append((key, Set(members), 1))
            }
        }
        for step in steps {
            switch (step.kind, reading(step)) {
            case (.read, _): add("read", step.paths.isEmpty ? [step.id] : step.paths)
            case (.edit, _) where title(step) != "Wrote the plan":
                add("changed", step.paths.isEmpty ? [step.id] : step.paths)
            case (_, .read(let files)?) where files.contains(where: { $0.contains("*") }): add("read files", [])
            case (_, .read(let files)?):
                // A variable names nothing: counted as the step's one file.
                let named = files.map { CommandReading.fileName($0) == nil ? step.id : $0 }
                add("read", named.isEmpty ? [step.id] : named)
            case (.search, _), (_, .searched(_)?): add("searched", [])
            case (_, .did(let sentence)?): add(lowered(sentence), [])
            case (.execute, nil): add("ran", [])
            default: add(lowered(title(step)), [])
            }
        }
        var words = parts.map { part -> String in
            switch part.key {
            case "read", "changed":
                let only = part.members.first.map { ($0 as NSString).lastPathComponent }
                let name = part.members.count == 1 && steps.allSatisfy { $0.id != only } ? only : nil
                let many = part.members.count == 1 ? "a file" : "\(part.members.count) files"
                return "\(part.key) \(name ?? many)"
            case "searched": return part.key
            case "ran": return part.count == 1 ? "ran a command" : "ran \(part.count) commands"
            default:
                let times = part.count == 1 ? "" : part.count == 2 ? " twice" : " \(part.count) times"
                return part.key + times
            }
        }
        if words.count > 4 {
            let more = parts.dropFirst(3).reduce(0) { $0 + $1.count }
            words = Array(words.prefix(3)) + ["\(more) more steps"]
        }
        let last = words.popLast() ?? ""
        let line = words.isEmpty ? last : "\(words.joined(separator: ", ")) and \(last)"
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    private static func lowered(_ sentence: String) -> String {
        sentence.prefix(1).lowercased() + sentence.dropFirst()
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
        case .read, .edit, .delete, .move:
            (step.paths.first ?? step.diffs.first?.path).map { ($0 as NSString).lastPathComponent }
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
        // A command nobody could read: the agent's description, quoted as its own words.
        if step.kind == .execute, reading(step) == nil, let said = purpose(step) { return "“\(said)”" }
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
    /// Its card is still at work: a step cut off when its session stopped stays "in progress", and nothing spins.
    let live: Bool
    @Environment(\.corePalette) private var palette

    var body: some View {
        switch status {
        case .inProgress where live: ProgressView().controlSize(.mini).accessibilityLabel("Working")
        case .pending, .inProgress:
            Text(status == .pending ? "Waiting" : "Stopped").coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.tertiary)
        case .completed:
            Image(systemName: "checkmark").coreFont(size: MacTextSize.meta, weight: .semibold)
                .foregroundStyle(palette.tone(.positive)).accessibilityLabel("Done")
        case .failed:
            Text("Failed").coreFont(size: MacTextSize.detail, weight: .medium).foregroundStyle(palette.tone(.critical))
        }
    }
}
