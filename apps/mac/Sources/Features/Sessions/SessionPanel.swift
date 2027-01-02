import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// The tallest one hunk's diff gets before it scrolls, and a whole file's.
private let hunkHeight: CGFloat = 240
private let fileDiffHeight: CGFloat = 360
/// The column a file's symbol sits in, so the names line up.
private let symbolColumn: CGFloat = 16

/// The side panel beside the conversation: the changes on the branch, the plan, the files it touched, and what it used.
struct SessionPanel: View {
    let session: Session
    let tab: SidePanel
    @Environment(SessionsModel.self) private var model
    /// Settings → AI Sessions → Show tokens and cost: off, the Usage tab is left out.
    @AppStorage(Prefs.showUsage) private var showUsage: Bool

    var body: some View {
        let timeline = model.stores.histories[session.id]
        let tab = !showUsage && self.tab == .usage ? .changes : self.tab
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                let tabs = SidePanel.allCases.filter { showUsage || $0 != .usage }
                // A narrow panel cut every tab to "Chan…": then one picker names the tab shown.
                ViewThatFits(in: .horizontal) {
                    CoreTabs(
                        "Side panel", tabs: tabs.map { CoreTab($0, $0.title) },
                        selection: Binding(get: { tab }, set: { model.open($0) })
                    )
                    .fixedSize()
                    CoreQuietPicker(
                        symbol: "sidebar.right", title: tab.title, help: "Show another part of the side panel"
                    ) {
                        tabs.map { item in
                            CoreDropdownItem(item.title, id: item.rawValue, checked: item == tab) { model.open(item) }
                        }
                    }
                }
                Spacer(minLength: 0)
                CoreIconButton(symbol: "xmark", label: "Close the side panel (⌥⌘P)") { model.togglePanel() }
            }
            switch tab {
            // A terminal scrolls itself.
            case .terminal: SessionTerminalTab(session: session)
            case .changes: scrolled { ChangesTab(session: session, edits: timeline?.edits(in: session.id) ?? []) }
            case .plan: scrolled { PlanTab(plan: timeline?.plan ?? []) }
            case .files: scrolled { FilesTab(steps: timeline?.steps ?? [], changed: model.changedPaths(session.id)) }
            case .usage: scrolled { UsageTab(session: session, timeline: timeline) }
            }
        }
        .padding(Space.s3)
        .frame(maxHeight: .infinity, alignment: .top)
        .coreWell(radius: Radius.cardMac)
    }

    private func scrolled(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView { content().frame(maxWidth: .infinity, alignment: .leading) }.scrollIndicators(.automatic)
    }
}

/// The branch's changes against its base, from the machine (`git diff`); while it can't be reached, the edits seen in
/// this conversation.
private struct ChangesTab: View {
    let session: Session
    let edits: [SessionTimeline.FileDiff]
    @Environment(SessionsModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                Text(session.branch.map { "On \($0)" } ?? "No branch yet").coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.tertiary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                CoreIconButton(symbol: "arrow.clockwise", label: "Check the changes again") {
                    Task { await model.loadChanges(session.id) }
                }
            }
            switch model.changes[session.id] {
            case nil:
                ForEach(0..<3, id: \.self) { _ in CoreSkeleton().frame(height: Space.s6) }
            case .loaded(let files) where files.isEmpty:
                Text("No changes on this branch yet.").coreFont(size: MacTextSize.body)
                    .foregroundStyle(GlassInk.secondary)
            case .loaded(let files):
                ForEach(Changes.byRepo(files), id: \.repo) { group in
                    if let repo = group.repo {
                        let branch = session.repoHeads.first { $0.repo == repo }?.name
                        Text([repo, branch.map { "on \($0)" }].compactMap { $0 }.joined(separator: " · "))
                            .coreFont(size: MacTextSize.detail, weight: .semibold).foregroundStyle(GlassInk.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(group.files) { file in
                        FileChange(
                            path: file.path, status: file.status, lines: DiffLine.lines(patch: file.patch),
                            patch: file.patch, sessionID: session.id, repo: file.repo)
                    }
                }
            case .failed(let why):
                CoreNotice(
                    symbol: "bolt.horizontal", title: "Can't read the branch right now", text: why, tone: .caution)
                if !edits.isEmpty {
                    Text("Edits in this conversation").coreFont(size: MacTextSize.detail, weight: .medium)
                        .foregroundStyle(GlassInk.secondary)
                    ForEach(Array(edits.enumerated()), id: \.offset) { _, edit in
                        FileChange(
                            path: edit.path, status: edit.oldText == nil ? "added" : "modified",
                            lines: DiffLine.lines(old: edit.oldText, new: edit.newText))
                    }
                }
            }
        }
        .task(id: session.id) { await model.loadChanges(session.id) }
    }
}

/// One changed file: its name, how it changed and its size; opens to its diff.
private struct FileChange: View {
    let path: String
    let status: String
    let lines: [DiffLine]
    /// The file's git patch, when it came from the branch: each hunk can then be taken back.
    var patch: String? = nil
    var sessionID: String? = nil
    /// Its repo across repos: a revert says which.
    var repo: String? = nil
    @Environment(SessionsModel.self) private var model
    @State private var open = false

    var body: some View {
        let counts = DiffLine.counts(lines)
        VStack(alignment: .leading, spacing: Space.s2) {
            Button {
                withAnimation(Motion.out(Motion.ui)) { open.toggle() }
            } label: {
                HStack(spacing: Space.s2) {
                    CoreDisclosureChevron(open: open).foregroundStyle(GlassInk.tertiary)
                    Text((path as NSString).lastPathComponent).foregroundStyle(GlassInk.primary).lineLimit(1)
                    Text(status.capitalized).foregroundStyle(GlassInk.tertiary)
                    Spacer(minLength: Space.s2)
                    CoreDiffCounts(added: counts.added, removed: counts.removed)
                }
                .coreFont(size: MacTextSize.detail)
                .contentShape(Rectangle())
            }
            .buttonStyle(CoreQuietPressStyle())
            .help(path)
            if open {
                if let patch, let sessionID, case let split = PatchHunks(patch), !split.hunks.isEmpty {
                    ForEach(Array(split.hunks.enumerated()), id: \.offset) { _, hunk in
                        VStack(alignment: .trailing, spacing: Space.s1) {
                            CoreDiffView(DiffLine.lines(patch: hunk), maxHeight: hunkHeight)
                            Button("Revert") {
                                Task { await model.revert(sessionID, patch: split.patch(hunk), repo: repo) }
                            }
                            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                            .disabled(model.sending)
                            .help("Take this change back in its working copy")
                        }
                    }
                } else {
                    CoreDiffView(lines, maxHeight: fileDiffHeight)
                }
            }
        }
    }
}

/// The agent's plan, each step with a square check.
private struct PlanTab: View {
    let plan: [SessionTimeline.PlanEntry]
    @Environment(\.corePalette) private var palette

    var body: some View {
        if plan.isEmpty {
            Text("No plan yet. Start in Plan first mode, or ask it to plan, and its steps show here.")
                .coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
        } else {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("\(plan.count { $0.status == .completed }) of \(plan.count) done")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                ForEach(Array(plan.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                        Image(systemName: symbol(entry.status))
                            .foregroundStyle(entry.status == .completed ? palette.tone(.positive) : GlassInk.tertiary)
                        Text(entry.content)
                            .foregroundStyle(entry.status == .completed ? GlassInk.tertiary : GlassInk.primary)
                            .strikethrough(entry.status == .completed)
                            .fontWeight(entry.status == .inProgress ? .semibold : .regular)
                    }
                    .coreFont(size: MacTextSize.body)
                }
            }
        }
    }

    private func symbol(_ status: SessionTimeline.PlanStatus) -> String {
        switch status {
        case .completed: "checkmark.square.fill"
        case .inProgress: "square.dotted"
        case .pending: "square"
        }
    }
}

/// The files it read, edited or searched, newest last; a click copies the path.
struct FilesTab: View {
    let steps: [SessionTimeline.Step]
    /// The files on its branch that differ from the base, including those a command wrote.
    var changed: [String] = []
    @Environment(SessionsModel.self) private var model
    @State private var copied: String?

    var body: some View {
        let files = Self.files(steps, changed: changed)
        if files.isEmpty {
            Text("It hasn't touched any files yet.").coreFont(size: MacTextSize.body).foregroundStyle(
                GlassInk.secondary)
        } else {
            VStack(alignment: .leading, spacing: Space.s2) {
                ForEach(files, id: \.path) { file in
                    let edited = file.kind == .edit
                    Button {
                        if edited {
                            model.open(.changes)
                        } else {
                            CoreClipboard.copy(file.path)
                            copied = file.path
                        }
                    } label: {
                        HStack(spacing: Space.s2) {
                            Image(systemName: StepText.symbol(file.kind)).foregroundStyle(GlassInk.tertiary)
                                .frame(width: symbolColumn)
                            Text((file.path as NSString).lastPathComponent).foregroundStyle(GlassInk.primary)
                            Text((file.path as NSString).deletingLastPathComponent).foregroundStyle(GlassInk.tertiary)
                                .truncationMode(.head)
                            Spacer(minLength: Space.s2)
                            if copied == file.path {
                                Text("Copied").foregroundStyle(GlassInk.tertiary).transition(.opacity)
                            }
                        }
                        .coreFont(size: MacTextSize.detail)
                        .lineLimit(1)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CoreQuietPressStyle())
                    .help(edited ? "Show its changes" : "Copy \(file.path)")
                }
            }
        }
    }

    /// Each path once, with the last thing done to it; a file changed on the branch counts as edited.
    static func files(_ steps: [SessionTimeline.Step], changed: [String] = []) -> [(
        path: String, kind: SessionTimeline.StepKind
    )] {
        var order: [String] = []
        var kinds: [String: SessionTimeline.StepKind] = [:]
        for step in steps {
            for path in step.paths + step.diffs.map(\.path) {
                if kinds[path] == nil { order.append(path) }
                kinds[path] = step.diffs.isEmpty ? step.kind : .edit
            }
        }
        for path in changed {
            if kinds[path] == nil { order.append(path) }
            kinds[path] = .edit
        }
        return order.map { ($0, kinds[$0] ?? .other) }
    }
}

/// What the session has used: its context, tokens and cost.
private struct UsageTab: View {
    let session: Session
    let timeline: SessionTimeline?
    @Environment(\.corePalette) private var palette
    @Environment(SessionsModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if let usage = timeline?.usage {
                VStack(alignment: .leading, spacing: Space.s2) {
                    Row(title: "Context", value: usage.percent)
                    CoreMeter(
                        usage.fraction, label: "Context used",
                        tint: usage.nearlyFull ? palette.tone(.caution) : palette.tone(.accent), track: GlassInk.well)
                    Text("\(usage.used.formatted()) of \(usage.size.formatted()) tokens")
                        .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                }
            }
            if let option = timeline?.setting("model"), let current = option.current {
                Row(title: "Model", value: ModelMenu.running(MenuChoice(current)))
                // Only a session that changed its model says what each one used: with one, the totals below say it.
                if let used = timeline?.modelUse, used.count > 1 {
                    ForEach(used, id: \.model) { use in
                        let choice = option.options.first { $0.value == use.model }
                        Row(
                            title: choice.map { ModelMenu.running(MenuChoice($0)) } ?? use.model,
                            value: "\(use.input.formatted()) in · \(use.output.formatted()) out"
                        )
                        .padding(.leading, Space.s3)
                    }
                }
            }
            if let effort = timeline?.setting("thought_level")?.current?.name { Row(title: "Effort", value: effort) }
            // The agent reports its tokens when a turn ends: before that there is no count, and "0" would be a wrong one.
            if session.usage.input + session.usage.output > 0 {
                Row(title: "Tokens in", value: session.usage.input.formatted())
                Row(title: "Tokens out", value: session.usage.output.formatted())
            } else {
                Row(title: "Tokens", value: "Counted when a turn ends")
            }
            if let cached = session.usage.cached, cached > 0 {
                Row(title: "Tokens from cache", value: cached.formatted())
            }
            if let cost = session.usage.costUsd ?? timeline?.usage?.cost {
                if model.stores.onPlan(session) {
                    Row(title: "Cost", value: "Part of the plan")
                        .help("At API prices it would be \(cost.formatted(.currency(code: "USD")))")
                } else {
                    Row(title: "Cost", value: cost.formatted(.currency(code: "USD")))
                }
            }
        }
    }

    private struct Row: View {
        let title: String
        let value: String

        var body: some View {
            HStack {
                Text(title).foregroundStyle(GlassInk.secondary)
                Spacer()
                Text(value).foregroundStyle(GlassInk.primary).monospacedDigit()
            }
            .coreFont(size: MacTextSize.body)
        }
    }
}

/// A file's git patch cut into its hunks, so each can be taken back on its own.
struct PatchHunks {
    /// The lines before the first hunk: `diff --git`, `---`, `+++`.
    let header: String
    let hunks: [String]

    init(_ patch: String) {
        var header: [String] = []
        var hunks: [[String]] = []
        for line in patch.components(separatedBy: "\n") {
            if line.hasPrefix("@@") {
                hunks.append([line])
            } else if hunks.isEmpty {
                header.append(line)
            } else if !line.isEmpty || !hunks[hunks.count - 1].isEmpty {
                hunks[hunks.count - 1].append(line)
            }
        }
        self.header = header.joined(separator: "\n")
        self.hunks = hunks.map { lines in
            var lines = lines
            while lines.last == "" { lines.removeLast() }
            return lines.joined(separator: "\n")
        }
    }

    /// A patch of the header and one hunk, as git applies it.
    func patch(_ hunk: String) -> String { header + "\n" + hunk + "\n" }
}
