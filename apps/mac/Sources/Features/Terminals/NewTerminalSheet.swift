import AinkradKit
import AinkradUI
import SwiftUI

/// The New Terminal sheet's choices: where (a machine), then which folder.
struct NewTerminalDraft: Identifiable, Equatable {
    enum Step { case machine, folder }
    enum Kind: CaseIterable { case home, project, session }

    let id = UUID()
    var machine: String
    var step = Step.machine
    var kind = Kind.home
    /// The project repo (`project id / repo name`) or AI Session picked.
    var pick: String?
}

/// New Terminal… (⌥⌘T): a machine, then its home folder, a project's repo or an AI Session's worktree. ⌘T skips all of
/// it and opens one in the last machine's home folder.
struct NewTerminalSheet: View {
    @Environment(TerminalsModel.self) private var model

    var body: some View {
        if let draft = model.draft {
            let machine = model.machine(draft.machine)
            CoreSheet(
                "New Terminal", symbol: Route.terminals.symbol,
                subtitle: draft.step == .machine
                    ? "Where should the shell run?" : "Which folder on \(machine?.name ?? "the machine")?",
                width: CoreSheetWidth.wide
            ) {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if draft.step == .machine { machines(draft) } else { folders(draft) }
                }
            } footer: {
                footer(draft)
            }
        }
    }

    /// Changes the draft through a copy: writing `model.draft?.x = …` in place crashed twice (exclusivity).
    private func edit(_ change: (inout NewTerminalDraft) -> Void) {
        guard var draft = model.draft else { return }
        change(&draft)
        model.draft = draft
    }

    // MARK: Step 1

    private func machines(_ draft: NewTerminalDraft) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Machine").coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
            VStack(spacing: Space.half) {
                ForEach(model.machines) { m in
                    let running = model.items.count { $0.machineID == m.id && !$0.state.isEnded }
                    RadioRow(
                        m.name,
                        subtitle: m.online
                            ? "Online · \(m.isMac ? "macOS" : "Linux")"
                            : "Offline · last seen \(m.lastSeen.map { RelativeAge.ago($0, now: .now) } ?? "a while ago")",
                        symbol: m.symbol, selected: draft.machine == m.id
                    ) {
                        edit {
                            $0.machine = m.id
                            $0.step = .folder
                        }
                    } trailing: {
                        if m.id == Prefs.terminalMachine.read(model.defaults) { CoreChip("Last used", compact: true) }
                        Text(m.online ? "\(running) running" : "Can’t open now")
                            .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                    }
                    .disabled(!m.online)
                }
            }
        }
    }

    // MARK: Step 2

    private func folders(_ draft: NewTerminalDraft) -> some View {
        let picks = choices(draft)
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text("Folder").coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
            CoreSegmented(
                "Folder",
                segments: [
                    CoreSegment(NewTerminalDraft.Kind.home, "Home folder", symbol: "house"),
                    CoreSegment(.project, "A project", symbol: Route.projects.symbol),
                    CoreSegment(.session, "An AI Session’s folder", symbol: Route.sessions.symbol),
                ],
                selection: Binding(
                    get: { draft.kind },
                    set: { kind in
                        edit {
                            $0.kind = kind
                            $0.pick = nil
                        }
                    }))
            switch draft.kind {
            case .home:
                Text("Opens **$SHELL -l** in the home folder.").coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.tertiary)
            case .project, .session:
                if picks.isEmpty {
                    Text(
                        draft.kind == .project
                            ? "No projects on \(model.machine(draft.machine)?.name ?? "this machine") yet."
                            : "No AI Sessions on \(model.machine(draft.machine)?.name ?? "this machine") right now."
                    )
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                } else {
                    VStack(spacing: Space.half) {
                        ForEach(picks, id: \.id) { pick in
                            RadioRow(
                                pick.title, subtitle: pick.detail, selected: (draft.pick ?? picks.first?.id) == pick.id
                            ) { edit { $0.pick = pick.id } }
                        }
                    }
                    if draft.kind == .session {
                        Text("The AI Session’s own worktree, so you see exactly what it changed.")
                            .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    }
                }
            }
        }
    }

    /// The folders of a kind on the draft's machine.
    private func choices(_ draft: NewTerminalDraft) -> [Choice] {
        switch draft.kind {
        case .home: return []
        case .project:
            return model.stores.projects.records.filter { $0.runnerId == draft.machine }.flatMap { project in
                let repos = (project.repos ?? []).sorted { $0.position < $1.position }
                guard !repos.isEmpty else {
                    return [
                        Choice(
                            id: project.id, title: project.name, detail: "Checked out on the machine",
                            folder: .init(kind: .project, id: project.id))
                    ]
                }
                return repos.map { repo in
                    Choice(
                        id: "\(project.id)/\(repo.name)", title: "\(project.name) / \(repo.name)",
                        detail: repo.defaultBranch.map { "On \($0)" } ?? "Checked out on the machine",
                        folder: .init(kind: .project, id: project.id, repo: repo.name))
                }
            }
        case .session:
            return model.stores.sessions.records.filter { $0.runnerId == draft.machine && $0.archived != true }.map {
                let project = model.stores.projects[$0.projectId]?.name
                return Choice(
                    id: $0.id, title: $0.title,
                    detail: [project, $0.branch].compactMap { $0 }.joined(separator: " · "),
                    folder: .init(kind: .session, id: $0.id))
            }
        }
    }

    private struct Choice {
        let id: String
        let title: String
        let detail: String
        let folder: Components.Schemas.TerminalFolder
    }

    // MARK: Footer

    @ViewBuilder private func footer(_ draft: NewTerminalDraft) -> some View {
        if draft.step == .machine {
            Text("⌘T opens one right away on \(model.quickMachine?.name ?? "the last machine").")
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            Spacer(minLength: Space.s3)
            Button("Cancel") { model.draft = nil }.buttonStyle(CoreButtonStyle(.secondary)).coreShortcut(.cancel)
            Button("Continue") { edit { $0.step = .folder } }
                .buttonStyle(CoreButtonStyle(.secondary)).coreShortcut(.primary)
                .disabled(model.machine(draft.machine)?.online != true)
        } else {
            Button("Back") { edit { $0.step = .machine } }.buttonStyle(CoreButtonStyle(.secondary))
            Spacer(minLength: Space.s3)
            Button("Cancel") { model.draft = nil }.buttonStyle(CoreButtonStyle(.secondary)).coreShortcut(.cancel)
            Button("Open Terminal") { open(draft) }
                .buttonStyle(CoreButtonStyle(.prominent, busy: model.creating)).coreShortcut(.primary)
                .disabled(draft.kind != .home && choices(draft).isEmpty)
        }
    }

    private func open(_ draft: NewTerminalDraft) {
        let picks = choices(draft)
        let pick = picks.first { $0.id == draft.pick } ?? picks.first
        switch draft.kind {
        case .home: model.create(on: draft.machine, folder: .init(kind: .home))
        case .project, .session:
            guard let pick else { return }
            model.create(on: draft.machine, folder: pick.folder, title: draft.kind == .session ? pick.title : nil)
        }
    }
}

/// End…: what it stops, with "Don't ask again". Return alone never ends anything: ⌘⏎ does, as in every dialog that
/// removes something.
struct EndTerminalSheet: View {
    let item: TerminalItem
    @Environment(TerminalsModel.self) private var model
    @State private var dontAsk = false

    var body: some View {
        let machine = model.machine(item.machineID)?.name ?? "its machine"
        CoreSheet("End “\(item.title)”?", symbol: "exclamationmark.triangle", hue: .amber) {
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("This stops what runs in it and closes the shell on \(machine). Its output goes with it.")
                    .fixedSize(horizontal: false, vertical: true)
                CoreCheckbox(
                    "Don’t ask again", detail: "You can turn it back on in Settings → Terminals.", isOn: $dontAsk)
            }
        } footer: {
            Button("Cancel") { model.confirming = nil }.buttonStyle(CoreButtonStyle(.secondary)).coreShortcut(.cancel)
            Button("End Terminal") { model.end(item.id, dontAsk: dontAsk) }
                .buttonStyle(CoreButtonStyle(.danger)).coreShortcut(.command)
        }
    }
}
