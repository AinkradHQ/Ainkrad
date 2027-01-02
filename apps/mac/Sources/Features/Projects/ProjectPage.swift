import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// A project as a place (Ahmed, 2026-12-12, the approved mockup `Designs/rebuild/projects`, `project.js`): a thin rail of
/// its pages, a header with its mark, its repos and the field that starts an AI Session here, and islands
/// that open on what is happening. Three columns from 1200 pt, two from 760, one below; ⌘1–⌘4 switch pages, ⌘[ goes
/// back to the gallery.
struct ProjectPage: View {
    let project: Project
    @Environment(ProjectsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @State private var width: CGFloat = 0
    @State private var newName = ""

    var body: some View {
        @Bindable var model = model
        // The layout follows the width the window or tile offers (a GeometryReader takes exactly that), never the page's
        // own: three columns are wider than a half-screen tile, so measuring the page kept it in three and it spilled
        // under the next window.
        GeometryReader { proxy in
            page
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .clipped()
                .onChange(of: proxy.size.width, initial: true) { width = proxy.size.width }
        }
        .background { keys }
        // The page can stay open for hours: its facts were read once, when it opened, so branches and pull requests
        // made since never showed (2027-01-01 walk). Core keeps GitHub's answer for minutes, so asking again is cheap.
        .task(id: project.id) {
            while !Task.isCancelled {
                await model.refreshFacts(project.id, refresh: false)
                try? await Task.sleep(for: .seconds(ProjectsModel.factsEvery))
            }
        }
        // An AI Session made or pushed a branch, or its pull request opened: GitHub has news now.
        .onChange(of: model.branchesKey(of: project.id)) { Task { await model.refreshFacts(project.id) } }
        .task(id: "\(project.id) \(model.page.timeline.days)") {
            await model.loadTimeline(project.id, days: model.page.timeline.days)
        }
        .coreModal(isPresented: $model.page.renaming) { renameSheet }
        .onChange(of: model.page.renaming) { if model.page.renaming { newName = project.name } }
        .coreModal(isPresented: signingIn) { GitHubSignInSheet() }
        .background {
            Color.clear.coreConfirm(
                "Remove \(model.page.removing?.name ?? "")?", isPresented: removingShown,
                message:
                    "New AI Sessions in \(project.name) no longer get this repo. Its branches and pull requests stay on GitHub, and you can add it back later.",
                confirmTitle: "Remove Repo", destructive: true
            ) {
                if let repo = model.page.removing { Task { await model.removeRepo(repo, from: project.id) } }
            }
        }
        .background {
            Color.clear.coreConfirm(
                "Delete \(project.name)?", isPresented: $model.page.deleting,
                message: "Its AI Sessions are kept, and its repos stay on GitHub. The project itself can't come back.",
                confirmTitle: "Delete Project", destructive: true
            ) { Task { await model.deleteProject(project) } }
        }
        .background { DeleteBranchesConfirm(project: project) }
    }

    /// The rail, the header and the section, at the width `body` gives it.
    private var page: some View {
        HStack(alignment: .top, spacing: Space.s3) {
            ProjectRail(project: project)
            VStack(spacing: Space.s3) {
                ProjectHeader(project: project, narrow: width < ProjectLayout.roomy, menu: menu)
                content.frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(Space.s4)
    }

    enum Layout { case one, two, three }

    private var layout: Layout {
        width >= ProjectLayout.threeColumns ? .three : width >= ProjectLayout.twoColumns ? .two : .one
    }

    @ViewBuilder private var content: some View {
        switch model.page.section {
        case .overview: ProjectOverview(project: project, layout: layout)
        case .sessions: ProjectSessionsPage(project: project, narrow: layout == .one)
        case .branches: ProjectBranchesPage(project: project, narrow: width < ProjectLayout.roomy)
        case .settings: ProjectSettingsPage(project: project)
        }
    }

    // MARK: The ••• menu

    private var menu: [CoreDropdownItem] {
        var items = [
            CoreDropdownItem("Rename…", symbol: "pencil") { model.page.renaming = true },
            CoreDropdownItem("Add Repo…", symbol: "plus") { model.startAddRepo(project) },
        ]
        let repos = project.repoList
        if repos.count > 1 {
            items += repos.map { repo in
                CoreDropdownItem("Remove \(repo.name)…", id: "remove \(repo.id)", symbol: "minus.circle") {
                    model.page.removing = repo
                }
            }
        }
        items.append(
            CoreDropdownItem("Project Settings", symbol: ProjectSection.settings.symbol) {
                model.page.section = .settings
            })
        items.append(
            CoreDropdownItem("Delete Project…", symbol: "trash", destructive: true) { model.page.deleting = true })
        return items
    }

    private var removingShown: Binding<Bool> {
        Binding {
            model.page.removing != nil
        } set: {
            if !$0 { model.page.removing = nil }
        }
    }

    private var signingIn: Binding<Bool> {
        Binding {
            model.signIn != nil
        } set: {
            if !$0 { model.signIn = nil }
        }
    }

    private var renameSheet: some View {
        CoreSheet("Rename Project", symbol: "pencil") {
            CoreTextField("Name", placeholder: project.name, text: $newName).onSubmit(rename)
        } footer: {
            CoreDialogFooter(
                cancel: CoreAction("Cancel", key: .cancel) { model.page.renaming = false },
                primary: CoreAction("Rename", key: .primary, run: rename))
        }
    }

    /// The field's Return and the Rename button's both land here: only the first renames.
    private func rename() {
        guard model.page.renaming else { return }
        model.page.renaming = false
        Task { await model.rename(project.id, to: newName) }
    }

    // MARK: Keys

    private var focused: Bool { shell.takesKeys(.projects) }

    /// ⌘1–⌘4 and ⌘[ as hidden buttons: they act only while this window is the focused one.
    private var keys: some View {
        ZStack {
            ForEach(ProjectSection.allCases, id: \.self) { section in
                Button(section.title) { model.page.section = section }
                    .keyboardShortcut(KeyEquivalent(section.key), modifiers: .command)
            }
            Button("Back to Projects") { model.open = nil }.keyboardShortcut("[", modifiers: .command)
        }
        .coreHiddenShortcuts(active: focused)
    }
}

/// The rail (the mockup's `.rail`): back, the project's mark, then one icon per page, a count only when something waits.
private struct ProjectRail: View {
    let project: Project
    @Environment(ProjectsModel.self) private var model
    /// Settings → Projects → Stale after, observed so a change shows at once.
    @AppStorage(Prefs.staleDays) private var staleDays: Int

    var body: some View {
        let stale = StaleBranch.all(
            model.repoFacts[project.id], project: project, now: .now, after: Prefs.clampedStale(staleDays)
        ).count
        VStack(spacing: Space.s2) {
            CoreIconButton(symbol: "chevron.left", label: "Back to Projects (⌘[)") { model.open = nil }
            ProjectArt(id: project.id, slot: model.slot(of: project.id), drifts: false).frame(
                width: Rail.mark, height: Rail.mark
            )
            .clipShape(coreShape(Radius.control))
            .help(project.name)
            .padding(.vertical, Space.s1)
            ForEach(ProjectSection.rail, id: \.self) { section in
                let selected = model.page.section == section
                CoreIconButton(symbol: section.symbol, label: "\(section.title) (⌘\(section.key))", selected: selected)
                {
                    model.page.section = section
                }
                .overlay(alignment: .topTrailing) {
                    if let n = ProjectSection.badge(
                        section, sessions: model.sessions(of: project.id), stale: stale)
                    {
                        CountBadge(n, tone: section == .sessions ? .caution : .neutral)
                            .scaleEffect(Rail.badgeScale)
                            .offset(x: Space.s2, y: -Space.s1)  // grid: ok on the icon's corner
                    }
                }
            }
            Spacer(minLength: 0)
            CoreIconButton(
                symbol: ProjectSection.settings.symbol, label: "Project Settings: name and repos (⌘4)",
                selected: model.page.section == .settings
            ) {
                model.page.section = .settings
            }
        }
        .padding(Space.s2)
        .frame(width: Rail.width)
        .frame(maxHeight: .infinity)
        .coreIsland()
    }
}

/// The header (the mockup's `.phead`): the mark, the name, its repos (and how many can't be fetched), the
/// field that starts an AI Session here, and the ••• menu.
private struct ProjectHeader: View {
    let project: Project
    let narrow: Bool
    let menu: [CoreDropdownItem]
    @Environment(ProjectsModel.self) private var model
    @Environment(\.corePalette) private var palette

    var body: some View {
        let fresh = model.sessions(of: project.id).isEmpty
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                ProjectArt(id: project.id, slot: model.slot(of: project.id), drifts: false).frame(
                    width: Rail.mark, height: Rail.mark
                )
                .clipShape(coreShape(Radius.control))
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(project.name).coreFont(size: MacTextSize.large, weight: .semibold)
                        .foregroundStyle(GlassInk.primary).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    facts
                }
                .layoutPriority(1)
                Spacer(minLength: Space.s3)
                if !narrow && !fresh { HereField(project: project, header: true).frame(maxWidth: Rail.field) }
                CoreDropdown(items: menu) {
                    Image(systemName: "ellipsis").coreFont(size: MacTextSize.body, weight: .medium)
                        .foregroundStyle(GlassInk.secondary)
                        .frame(width: MacSize.controlMd, height: MacSize.controlMd)
                        .contentShape(coreShape(Radius.control))
                }
                .help("More for this project: Rename, Add Repo, Remove Repo, Project Settings, Delete")
            }
            if narrow && !fresh { HereField(project: project, header: true) }
        }
        .padding(Space.s3)
        .coreIsland()
    }

    private var facts: some View {
        let repos = project.repoList
        let bad = model.repoFacts[project.id]?.repos.count { $0.fetchState == .cantFetch } ?? 0
        return HStack(spacing: Space.s3) {
            HStack(spacing: Space.s1) {
                Image(systemName: "shippingbox").accessibilityHidden(true)
                Text(repos.count == 1 ? "1 repo" : "\(repos.count) repos")
                if bad > 0 { Text("· \(bad) can't fetch").foregroundStyle(GlassInk.amberInk) }
            }
            .help(repos.map { Project.fullName($0.repoUrl) }.joined(separator: ", "))
        }
        .coreFont(size: MacTextSize.detail)
        .foregroundStyle(GlassInk.secondary)
        .lineLimit(1)
    }
}

/// "Start an AI Session here…" (the mockup's `Here()`): the focus as a chip, the task, Return starts. The box grows
/// with the task, and once there is one it shows the agent, mode and machine under it. In the header the chip is a menu
/// of the project and each repo; under a row it names that branch or pull request, and Escape closes it. When the
/// machine is offline or has no agent, the field is off and says why.
struct HereField: View {
    let project: Project
    /// The header's field: its focus comes from the page and its chip is a menu.
    var header = false
    /// A row's own focus; nil in the header.
    var focus: StartFocus?
    var placeholder: String?
    var big = false
    var close: (() -> Void)?
    @Environment(ProjectsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @State private var text = ""
    @State private var draft = SessionDraft()
    @FocusState private var typing: Bool

    var body: some View {
        let blocker = model.startBlocker(project)
        VStack(alignment: .leading, spacing: 0) {
            line(blocker)
                .frame(minHeight: big ? MacSize.controlLg + Space.s3 : MacSize.controlLg + Space.s1)
            if !text.isEmpty {
                CoreFlow(spacing: Space.s1, lineSpacing: Space.s1) {
                    AgentPicker(draft: $draft, stores: model.stores)
                    ModePicker(draft: $draft, stores: model.stores)
                    MachinePicker(draft: $draft, stores: model.stores)
                }
                .lineLimit(1)
                .padding(.bottom, Space.s1)
            }
        }
        .padding(.horizontal, Space.s2)
        .background(GlassInk.well, in: coreShape(Radius.control))
        .help(blocker ?? "")
        .onAppear {
            draft.preset = .stored(model.defaults)
            if close != nil || big { typing = true }
        }
        // Read again as a task begins: a default changed in Settings since the box appeared counts.
        .onChange(of: text.isEmpty) { _, empty in if !empty { draft.preset = .stored(model.defaults) } }
        .onChange(of: model.page.focusRequest) { if header { typing = true } }
    }

    private func line(_ blocker: String?) -> some View {
        let focus = self.focus ?? model.page.focus
        return HStack(spacing: Space.s2) {
            if header && project.repoList.count > 1 {
                CoreDropdown(items: focusItems(focus)) { FocusChip(focus: focus, project: project, menu: true) }
                    .help("Pick what the AI Session is about. It still gets every repo.")
                    .accessibilityLabel("What it's about: \(focus.label(project))")
            } else {
                FocusChip(focus: focus, project: project, menu: false)
            }
            // Wraps and grows: one line showed the first eight words of a long task (2027-01-01 walk).
            TextField(blocker ?? placeholder ?? focus.placeholder, text: $text, axis: .vertical)
                .lineLimit(1...6)
                .padding(.vertical, Space.s1)
                .textFieldStyle(.plain)
                .coreFont(size: MacTextSize.body)
                .focused($typing)
                .disabled(blocker != nil)
                // On the field, not the whole box: there it named the menu and Start the same (2026-12-25 walk).
                .accessibilityLabel("Task for an AI Session in \(focus.label(project))")
                .onSubmit(start)
                .onExitCommand {
                    text = ""
                    typing = false
                    close?()
                }
            if blocker != nil {
                // Every blocker (no machine, offline, no agent) is fixed in Machines: on the machine's page, where it
                // installs agents, or on the map, where one is added.
                Button("Open Machines") { shell.openMachine?(model.startMachine(project)) }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .fixedSize()
                    .help("Open Machines to add a machine or install an agent")
            }
            if !text.isEmpty {
                let reason = model.startBlocker(project, picked: draft)
                Button(model.starting ? "Starting…" : "Start") { start() }
                    .buttonStyle(CoreButtonStyle(.prominent, size: .small, busy: model.starting))
                    .environment(\.coreKeycap, "⏎")
                    .fixedSize()
                    .disabled(reason != nil)
                    .help(reason ?? "Start the AI Session (Return)")
            }
        }
    }

    private func start() {
        let prompt = text
        let focus = self.focus ?? model.page.focus
        Task {
            if await model.start(prompt, focus: focus, in: project, picked: draft) != nil {
                text = ""
                // The picks were for that one; the next starts as Settings say.
                draft = SessionDraft(preset: .stored(model.defaults))
                // The header's repo focus was for this one AI Session; the next starts from the whole project again.
                if self.focus == nil { model.page.focus = .project }
                close?()
            }
        }
    }

    private func focusItems(_ current: StartFocus) -> [CoreDropdownItem] {
        ([StartFocus.project] + project.repoList.map { StartFocus(repo: $0.name) })
            .map { option in
                CoreDropdownItem(
                    option.label(project), id: option.repo ?? "", symbol: option.symbol, checked: option == current
                ) { model.page.focus = option }
            }
    }
}

/// The focus as a small chip: its symbol and its words.
private struct FocusChip: View {
    let focus: StartFocus
    let project: Project
    let menu: Bool

    var body: some View {
        HStack(spacing: Space.s1) {
            Image(systemName: focus.symbol).accessibilityHidden(true)
            Text(focus.label(project)).lineLimit(1)
            if menu { Image(systemName: "chevron.down").coreFont(size: MacTextSize.meta - 2, weight: .semibold) }
        }
        .coreFont(size: MacTextSize.meta, weight: .semibold)
        .foregroundStyle(GlassInk.primary)
        .padding(.horizontal, Space.s2)
        .frame(height: MacSize.controlSm)
        .background(GlassInk.dimHover, in: coreShape(Radius.chip))
        .fixedSize()
    }
}

/// Delete Branches…: names the count and the branches, and says what is lost: nothing, or which commits.
private struct DeleteBranchesConfirm: View {
    let project: Project
    @Environment(ProjectsModel.self) private var model
    /// Settings → Projects → Stale after, observed so a change shows at once.
    @AppStorage(Prefs.staleDays) private var staleDays: Int

    var body: some View {
        let stale = StaleBranch.all(
            model.repoFacts[project.id], project: project, now: .now, after: Prefs.clampedStale(staleDays))
        let picked = BranchItem.all(model.repoFacts[project.id], project: project, stale: stale, gone: model.page.gone)
            .filter { $0.deletable && model.page.picked.contains($0.id) }
        Color.clear.coreConfirm(
            picked.count == 1 ? "Delete 1 Branch?" : "Delete \(picked.count) Branches?",
            isPresented: Bindable(model).page.confirmingDelete,
            message: "\(BranchItem.loss(picked)) They go from GitHub: \(BranchItem.names(picked)). "
                + "Undo brings each back at its last commit.",
            confirmTitle: picked.count == 1 ? "Delete Branch" : "Delete Branches", destructive: true
        ) {
            Task { await model.deleteBranches(picked.map { BranchName(repo: $0.repo, name: $0.name) }, in: project) }
        }
    }
}

/// The rail's and header's sizes (the mockup's `.rail`, `.ptile`, `.here`).
private enum Rail {
    static let width: CGFloat = 56
    static let mark: CGFloat = 40
    static let field: CGFloat = 520
    static let badgeScale: CGFloat = 0.8
}

enum ProjectLayout {
    static let threeColumns: CGFloat = 1200
    static let twoColumns: CGFloat = 760
    /// Below this the header's field and the Branches page's filters take a line of their own: side by side, a
    /// third of a wide screen cut the title, the field and the branch names to stubs (2027-01-01 walk).
    static let roomy: CGFloat = 1000
    /// The side column (Pulse, Repos) in three columns.
    static let side: CGFloat = 300
    /// The timeline row's height in three columns: two rows of tiles.
    static let timeline: CGFloat = 248
}
