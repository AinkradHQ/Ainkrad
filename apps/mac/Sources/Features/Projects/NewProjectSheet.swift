import AinkradKit
import AinkradUI
import SwiftUI

/// New Project (the mockup's `wizard.js`): pick one or more repos from GitHub, or paste a link, then confirm the name, the
/// machine and each repo's default branch. Return continues and creates, Escape cancels.
struct NewProjectSheet: View {
    @Environment(ProjectsModel.self) private var model

    var body: some View {
        if let draft = model.draft, let project = draft.addingTo.flatMap({ model.stores.projects[$0] }) {
            // Add Repo…: the same picker, one step, the repos join the project.
            CoreSheet("Add Repos to \(project.name)", symbol: "plus", width: CoreModalWidth.wide) {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("New AI Sessions get these repos too, beside the others.")
                    RepoPicker(draft: draft)
                    if let problem = model.problem {
                        CoreNotice(symbol: "exclamationmark.triangle", title: problem, tone: .critical)
                    }
                }
            } footer: {
                Button("Cancel") { model.draft = nil }.buttonStyle(CoreButtonStyle(.secondary)).coreShortcut(.cancel)
                Spacer(minLength: Space.s3)
                Button(draft.picks.count > 1 ? "Add \(draft.picks.count) Repos" : "Add Repo") {
                    Task { await model.addRepos() }
                }
                .buttonStyle(CoreButtonStyle(.prominent, busy: model.creating)).coreShortcut(.primary)
                .disabled(draft.picks.isEmpty || model.creating)
            }
        } else if let draft = model.draft {
            CoreSheet(
                draft.step == .repos ? "New Project" : "Confirm Project", symbol: Route.projects.symbol,
                width: CoreModalWidth.wide
            ) {
                VStack(alignment: .leading, spacing: Space.s3) {
                    CoreStepper(["Repos", "Details"], at: draft.step == .repos ? 0 : 1)
                    if draft.step == .repos { RepoPicker(draft: draft) } else { ProjectDetails(draft: draft) }
                }
            } footer: {
                footer(draft)
            }
        }
    }

    /// Cancel or Back on the left, the step's action on the right with Return; Escape cancels on either step.
    @ViewBuilder private func footer(_ draft: NewProjectDraft) -> some View {
        if draft.step == .repos {
            Button("Cancel") { model.draft = nil }.buttonStyle(CoreButtonStyle(.secondary)).coreShortcut(.cancel)
            Spacer(minLength: Space.s3)
            Button("Continue") { model.draft?.step = .confirm }
                .buttonStyle(CoreButtonStyle(.prominent)).coreShortcut(.primary)
                .disabled(!draft.canContinue)
        } else {
            Button("Back") { model.draft?.step = .repos }.buttonStyle(CoreButtonStyle(.secondary))
            Button("Cancel") { model.draft = nil }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Spacer(minLength: Space.s3)
            Button(model.creating ? "Creating…" : "Create Project") { Task { await model.create() } }
                .buttonStyle(CoreButtonStyle(.prominent, busy: model.creating)).coreShortcut(.primary)
                .disabled(!draft.canCreate || model.creating)
        }
    }
}

/// Step 1: the search (or a pasted link), the list with its states, and the tray of picked repos. ↑ ↓ move through the
/// rows from the search field, Space or Return picks the row under the cursor.
private struct RepoPicker: View {
    let draft: NewProjectDraft
    @Environment(ProjectsModel.self) private var model
    @FocusState private var focused: Bool
    /// The row the arrow keys are on; nil until one is pressed, and again after typing.
    @State private var cursor: Int?
    /// Settings → Projects → Owners in New Project, observed while the sheet is open.
    @AppStorage(Prefs.owners) private var ownersText: String

    private var owners: [String] { OwnerFilter.parse(ownersText) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Text("Pick the GitHub repos Core works on together.").foregroundStyle(GlassInk.secondary)
            CoreSearchField("Search your repositories or paste a GitHub link", text: query, focus: $focused)
                .onAppear { focused = true }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.space) { pickCursor() }
                .onKeyPress(.return) { pickCursor() }
            // A fixed height, so the sheet never jumps as the list's state changes.
            list.frame(height: Picker.listHeight, alignment: .top).clipped()
            tray
            if draft.full { CoreFieldError("At most \(NewProjectDraft.mostRepos) repos in a project.") }
        }
        .onChange(of: draft.query) { cursor = nil }
        .task(id: draft.query) { await model.searchGitHub(draft.query) }
    }

    /// The rows the keys move through: the search's hits, in order.
    private var rows: [GitHubRepo] {
        guard case .search = draft.reading else { return [] }
        return model.hits(draft, owners: owners)
    }

    private func move(_ by: Int) -> KeyPress.Result {
        let count = rows.count
        guard count > 0 else { return .ignored }
        cursor = min(max((cursor ?? (by > 0 ? -1 : count)) + by, 0), count - 1)
        return .handled
    }

    private func pickCursor() -> KeyPress.Result {
        guard let cursor, rows.indices.contains(cursor) else { return .ignored }
        model.draft?.toggle(rows[cursor])
        return .handled
    }

    private var query: Binding<String> {
        Binding {
            model.draft?.query ?? ""
        } set: {
            model.draft?.query = $0
        }
    }

    @ViewBuilder private var list: some View {
        switch (draft.reading, model.repos) {
        case (.bad(let why), _):
            VStack(alignment: .leading, spacing: 0) {
                CoreFieldError(why)
                quiet("Fix the link above, or search your repositories by name.")
            }
        case (.link(let full), let repos):
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    heading("From the link", count: nil)
                    if case .loaded(let all) = repos,
                        let known = all.first(where: { $0.fullName.lowercased() == full.lowercased() })
                    {
                        RepoRow(repo: .init(known, draft: draft), on: draft.isPicked(known.fullName)) {
                            model.draft?.toggle(known)
                        }
                    } else {
                        RepoRow(repo: .link(full, draft: draft), on: draft.isPicked(full)) {
                            model.draft?.pickLink(full)
                        }
                    }
                }
            }
        case (_, .signedOut):
            CoreStateCard(
                symbol: "person.crop.circle.badge.questionmark", title: "Sign in to see your repositories",
                line:
                    "Core lists your GitHub repos once it has a GitHub login: run “ainkrad login github” on a computer paired with it. A public repo link works without signing in.",
                secondary: CoreAction("Copy Command") { CoreClipboard.copy("ainkrad login github") },
                primary: CoreAction("Try Again") { Task { await model.loadRepos() } }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case (_, .failed(let why)):
            CoreStateCard(
                symbol: "exclamationmark.triangle", title: "Unable to load your repositories", line: why,
                primary: CoreAction("Try Again") { Task { await model.loadRepos() } }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case (_, .loading):
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                heading("Loading your repositories…", count: nil)
                ForEach(0..<Picker.skeletonRows, id: \.self) { i in
                    HStack(spacing: Space.s3) {
                        CoreSkeleton(coreShape(Picker.skeletonRadius)).frame(width: Space.s4, height: Space.s4)
                        VStack(alignment: .leading, spacing: Space.s2 - 2) {
                            CoreSkeleton(coreShape(Picker.skeletonRadius)).frame(
                                width: Picker.skeletonWidth(i), height: Space.s3 - 2)
                            CoreSkeleton(coreShape(Picker.skeletonRadius)).frame(
                                width: Picker.skeletonShort, height: Space.s2 + 1)
                        }
                    }
                    .padding(.horizontal, Space.s3 - 2).frame(height: Picker.rowHeight)
                }
            }
        case (.search(let text), .loaded(let all)):
            let hits = model.hits(draft, owners: owners)
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s1 / 2) {
                        heading("Your repositories", count: hits.count)
                        ForEach(Array(hits.enumerated()), id: \.element.fullName) { i, repo in
                            RepoRow(
                                repo: .init(repo, draft: draft), on: draft.isPicked(repo.fullName),
                                current: cursor == i
                            ) { model.draft?.toggle(repo) }
                            .id(i)
                        }
                        if hits.isEmpty {
                            quiet(
                                all.isEmpty
                                    ? "This GitHub login reaches no repositories. Paste a public repo's link instead."
                                    : "No repo matches “\(text)”. Paste its link instead.")
                        }
                    }
                }
                .scrollIndicators(.automatic)
                .onChange(of: cursor) { if let cursor { scroller.scrollTo(cursor) } }
            }
        }
    }

    private func heading(_ title: String, count: Int?) -> some View {
        HStack {
            Text(title)
            Spacer()
            if let count { Text("\(count)").monospacedDigit() }
        }
        .coreFont(size: MacTextSize.detail, weight: .semibold)
        .foregroundStyle(GlassInk.tertiary)
        .padding(.horizontal, Space.s2)
        .padding(.vertical, Space.s1)
    }

    private func quiet(_ text: String) -> some View {
        Text(text).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, Space.s5)
    }

    /// The picked repos, each with a way to take it out; or what picking does.
    @ViewBuilder private var tray: some View {
        if draft.picks.isEmpty {
            Text("Pick one or more repos. An AI Session gets all of them, side by side.")
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                .frame(minHeight: MacSize.controlLg, alignment: .leading)
        } else {
            CoreFlow(spacing: Space.s2 - 2, lineSpacing: Space.s2 - 2) {
                Text(draft.picks.count == 1 ? "1 repo" : "\(draft.picks.count) repos")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                ForEach(draft.picks) { pick in
                    HStack(spacing: Space.s1) {
                        Text(pick.fullName).coreFont(size: MacTextSize.detail, weight: .medium).lineLimit(1)
                        Button {
                            model.draft?.toggle(pick)
                        } label: {
                            Image(systemName: "xmark").coreFont(size: MacTextSize.meta, weight: .semibold)
                                .frame(width: MacSize.controlSm, height: MacSize.controlSm)
                                .contentShape(coreShape(Radius.chip))
                        }
                        .buttonStyle(CoreQuietPressStyle(hoverFill: true))
                        .help("Remove \(pick.fullName)")
                        .accessibilityLabel("Remove \(pick.fullName)")
                    }
                    .padding(.leading, Space.s3 - 2)
                    .padding(.trailing, Space.s1 / 2)
                    .frame(height: Picker.chipHeight)
                    .background(GlassInk.selection, in: coreShape(Radius.chip))
                }
            }
            .frame(minHeight: MacSize.controlLg, alignment: .leading)
        }
    }
}

/// One repo in the list: the tick box, its name over its detail, Private, all one button. A repo already in the project
/// (Add Repo…) can't be picked and says so; one in another project says that and can still be picked.
private struct RepoRow: View {
    struct Item {
        let fullName: String
        let detail: String
        let isPrivate: Bool
        var taken = false
        /// Its main language, for the dot at the right (the mockup's `repoRow`).
        var language: String?

        init(_ repo: GitHubRepo, draft: NewProjectDraft) {
            fullName = repo.fullName
            isPrivate = repo._private
            language = repo.language
            taken = draft.isTaken(repo.fullName)
            // "Swift · updated 3 h ago", as the mockup words it; the default branch shows on the next step.
            let about = [
                repo.language ?? (repo._private ? "Private repo" : "Public repo"),
                repo.pushedAt.map { "updated \(BranchWords.ago($0))" },
            ].compactMap { $0 }.joined(separator: " · ")
            detail = taken ? "Already in this project" : draft.isUsed(repo.fullName) ? "Already in a project" : about
        }

        private init(fullName: String, detail: String, taken: Bool) {
            self.fullName = fullName
            self.detail = detail
            self.taken = taken
            isPrivate = false
        }

        static func link(_ fullName: String, draft: NewProjectDraft) -> Item {
            let taken = draft.isTaken(fullName)
            return Item(fullName: fullName, detail: taken ? "Already in this project" : "From the link", taken: taken)
        }
    }

    let repo: Item
    let on: Bool
    /// The arrow keys are on it.
    var current = false
    let toggle: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: Space.s3 - 2) {
                CoreCheckMark(on: on)
                VStack(alignment: .leading, spacing: 0) {
                    Text(repo.fullName).coreFont(size: MacTextSize.body, weight: .medium).foregroundStyle(
                        GlassInk.primary
                    )
                    .lineLimit(1).truncationMode(.middle)
                    Text(repo.detail).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary).lineLimit(1)
                }
                Spacer(minLength: Space.s2)
                if repo.isPrivate { CoreChip("Private", symbol: "lock") }
                if let language = repo.language {
                    StatusDot(color: LanguageBar.colour(language)).help(language)
                }
            }
            .padding(.horizontal, Space.s3 - 2)
            .frame(maxWidth: .infinity, minHeight: Picker.rowHeight, alignment: .leading)
            .background(
                on ? GlassInk.selection : hover || current ? GlassInk.well : .clear, in: coreShape(Radius.control)
            )
            .contentShape(coreShape(Radius.control))
            .opacity(repo.taken ? Picker.takenOpacity : 1)
        }
        .buttonStyle(.plain)
        .disabled(repo.taken)
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .help(repo.taken ? "Already in this project" : on ? "Remove \(repo.fullName)" : "Add \(repo.fullName)")
        .accessibilityLabel(repo.fullName)
        .accessibilityValue(on ? "Picked" : "Not picked")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// Step 2: the project's picture, its name, its machine, and each repo's default branch.
private struct ProjectDetails: View {
    let draft: NewProjectDraft
    @Environment(ProjectsModel.self) private var model
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Text(
                "Core filled these in from \(draft.picks.count == 1 ? "1 repo" : "\(draft.picks.count) repos"). Change anything you like."
            )
            .foregroundStyle(GlassInk.secondary)
            // The picture follows the slot, not the id (unknown until Core makes it): the next slot is the one it gets.
            ProjectArt(id: draft.trimmedName.lowercased(), slot: model.stores.projects.records.count, drifts: false)
                .frame(height: Picker.previewHeight)
                .clipShape(coreShape(Radius.cardMac))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.s3, verticalSpacing: Space.s3) {
                GridRow {
                    label("Name")
                    VStack(alignment: .leading, spacing: Space.s1) {
                        TextField("", text: name, prompt: Text("Project name"))
                            .textFieldStyle(.plain).autocorrectionDisabled().focused($nameFocused)
                            .coreFont(size: MacTextSize.body)
                            .padding(.horizontal, Space.s3)
                            .frame(height: MacSize.controlLg)
                            .coreFieldSurface(focused: nameFocused, error: draft.trimmedName.isEmpty)
                            .accessibilityLabel("Name")
                        if draft.trimmedName.isEmpty { CoreFieldError("Give the project a name.") }
                    }
                }
                GridRow {
                    label("Machine")
                    VStack(alignment: .leading, spacing: Space.s1) {
                        CoreSelect(nil, selection: runner, options: machines)
                        Text("Where its AI Sessions run, with a worktree of each repo.")
                            .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                    }
                }
                GridRow(alignment: .top) {
                    label("Default branches").padding(.top, Space.s2)
                    VStack(spacing: Space.s2 - 2) {
                        ForEach(draft.picks) { pick in BranchRow(pick: pick, list: draft.branchLists[pick.fullName]) }
                    }
                }
            }
            if let problem = model.problem { CoreFieldError(problem) }
        }
        .task { await model.loadBranches() }
    }

    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(GlassInk.secondary).frame(width: Picker.labelWidth, alignment: .leading)
    }

    private var name: Binding<String> {
        Binding {
            model.draft?.name ?? ""
        } set: {
            model.draft?.name = $0
        }
    }

    private var runner: Binding<String> {
        Binding {
            model.draft?.runnerID ?? ""
        } set: {
            model.draft?.runnerID = $0
        }
    }

    /// Online machines first, each group in the stores' order.
    private var machines: [CoreSelectOption<String>] {
        let all = model.stores.runners.records
        return (all.filter(\.online) + all.filter { !$0.online }).map {
            CoreSelectOption(
                $0.id, $0.name, symbol: "desktopcomputer",
                note: $0.online ? "online" : "offline, its AI Sessions wait until it is back")
        }
    }
}

/// A picked repo with the branch new AI Sessions start from: a dropdown of the repo's branches, its default picked and
/// marked. While they load it shows the default, disabled; if they can't load, the default stays with the reason.
private struct BranchRow: View {
    let pick: NewProjectDraft.Pick
    let list: NewProjectDraft.BranchList?
    @Environment(ProjectsModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Space.s3 - 2) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(pick.fullName.split(separator: "/").last.map(String.init) ?? pick.fullName)
                        .coreFont(size: MacTextSize.body, weight: .medium)
                    Text(pick.fullName).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                }
                .lineLimit(1)
                Spacer(minLength: Space.s2)
                CoreSelect(nil, selection: branch, options: options)
                    .frame(width: Picker.branchWidth)
                    .disabled(!loaded)
                    .help("The branch new AI Sessions start from in this repo")
            }
            if case .failed(let why) = list {
                Text(why).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary).lineLimit(1)
                    .help(why)
            }
        }
        .padding(.leading, Space.s3 - 2)
        .padding(.trailing, Space.s2 - 2)
        .padding(.vertical, Space.s2 - 2)
        .background(GlassInk.well, in: coreShape(Radius.control))
    }

    private var loaded: Bool {
        if case .loaded = list { true } else { false }
    }

    /// The repo's branches with the default marked; until they load, only the branch it has (empty: GitHub's default).
    private var options: [CoreSelectOption<String>] {
        guard case .loaded(let main, let names) = list else {
            return [option(pick.branch, title: pick.branch.isEmpty ? "GitHub's default" : pick.branch, main: "")]
        }
        // Every branch: a long list scrolls and gets the menu's search field. The picked one stays even if GitHub no
        // longer lists it.
        var shown = names
        if !pick.branch.isEmpty, !shown.contains(pick.branch) { shown.append(pick.branch) }
        return shown.map { option($0, title: $0, main: main) }
    }

    private func option(_ name: String, title: String, main: String) -> CoreSelectOption<String> {
        CoreSelectOption(name, title, symbol: "arrow.triangle.branch", note: name == main ? "default" : nil)
    }

    private var branch: Binding<String> {
        let name = pick.fullName
        return Binding {
            pick.branch
        } set: {
            model.draft?.setBranch($0, of: name)
        }
    }
}

/// The sheet's sizes (the mockup's `.sheet`, `.repos`, `.frm2`, `.rrow`).
private enum Picker {
    static let listHeight: CGFloat = 280
    static let rowHeight: CGFloat = 48
    static let chipHeight: CGFloat = 26
    static let skeletonRows = 5
    static let skeletonRadius: CGFloat = 3
    static let skeletonShort: CGFloat = 96
    static func skeletonWidth(_ i: Int) -> CGFloat { CGFloat(160 + (i * 52) % 140) }
    static let previewHeight: CGFloat = 112
    static let labelWidth: CGFloat = 120
    static let branchWidth: CGFloat = 176
    static let takenOpacity: Double = 0.5
}
