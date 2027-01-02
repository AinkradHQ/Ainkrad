import AinkradKit
import AinkradUI
import Combine
import SwiftUI

/// Project Settings' two cards on how the project works: its base branch, branch prefix and draft choice, and the
/// note the Brain tells its AI Sessions.
struct ProjectHowSections: View {
    let project: Project

    var body: some View {
        ProjectBranchCard(project: project).id(project.id)
        ProjectNoteCard(project: project).id(project.id)
    }
}

private struct ProjectBranchCard: View {
    let project: Project
    @Environment(ProjectsModel.self) private var model
    @State private var base = SavedField()
    @State private var prefix = SavedField()
    @FocusState private var baseFocused: Bool
    @FocusState private var prefixFocused: Bool

    var body: some View {
        GlassSection("Branches and pull requests", symbol: "arrow.triangle.branch", hue: .accent, index: 1) {
            if ProjectHow.hasOwn(project) {
                Button("Use Starting Values") {
                    Task { await model.setBranches(project.id, base: "", prefixOwn: false, draftOwn: false) }
                }
                .buttonStyle(CoreButtonStyle(.plain, size: .small))
                .help("Go back to each repo’s default branch and the prefix and drafts of Settings")
            }
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                CoreSettingLine("Base branch", sub: "New work starts from it, and pull requests target it.") {
                    CoreTextField("", placeholder: repoDefault, text: $base.text)
                        .focused(by: $baseFocused)
                        .onSubmit { saveBase(again: true) }
                        .frame(width: SettingsControl.width)
                        .accessibilityLabel("Base branch")
                }
                problem(Prefs.branchProblem(base.text))
                // The sub line stays as it is: one that changed while typing would move the field and drop its focus.
                CoreSettingLine("Branch prefix", sub: "What new branch names start with.") {
                    CoreTextField("", placeholder: "None", text: $prefix.text)
                        .focused(by: $prefixFocused)
                        .onSubmit { savePrefix(again: true) }
                        .frame(width: SettingsControl.width)
                        .accessibilityLabel("Branch prefix")
                }
                // Under the row: words beside the field would widen it, move it and drop its focus.
                let refused = Prefs.prefixProblem(prefix.text)
                problem(refused)
                // A refused prefix is told to no session: its example would read as if it were.
                if refused == nil {
                    Text(ProjectHow.prefixHelp(prefix.text))
                        .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SwitchLine(
                    title: "Open pull requests as drafts", sub: "You mark them ready after you look.",
                    isOn: Binding(
                        get: { ProjectHow.drafts(of: project, model.defaults) },
                        set: { on in Task { await model.setBranches(project.id, draft: on) } }))
            }
        }
        .onChange(of: project.baseBranch, initial: true) { base.load(project.baseBranch ?? "") }
        .onChange(of: ProjectHow.prefix(of: project, model.defaults), initial: true) { loadPrefix() }
        // Settings → Projects may change the app's prefix while this page is open.
        .onReceive(
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)
        ) { _ in
            if ProjectHow.prefix(of: project, model.defaults) != prefix.loaded { loadPrefix() }
        }
        .onChange(of: baseFocused) { if !baseFocused { saveBase() } }
        .onChange(of: prefixFocused) { if !prefixFocused { savePrefix() } }
        .onDisappear {
            saveBase()
            savePrefix()
        }
    }

    /// What an empty base field stands for: the repos' default, when they share one.
    private var repoDefault: String {
        let names = Set(project.repoList.compactMap(\.defaultBranch))
        return names.count == 1 ? names.first ?? "Each repo’s own" : "Each repo’s own"
    }

    private func saveBase(again: Bool = false) {
        guard let typed = base.take(again: again, unless: Prefs.branchProblem) else { return }
        Task { await model.setBranches(project.id, base: typed) }
    }

    private func loadPrefix() {
        prefix.load(ProjectHow.prefix(of: project, model.defaults))
    }

    private func savePrefix(again: Bool = false) {
        guard let typed = prefix.take(again: again, unless: Prefs.prefixProblem) else { return }
        Task { await model.setBranches(project.id, prefix: typed) }
    }

    @ViewBuilder private func problem(_ words: String?) -> some View {
        if let words {
            Text(words).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.amberInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ProjectNoteCard: View {
    let project: Project
    @Environment(ProjectsModel.self) private var model
    /// What is being typed; nil while the note is only read.
    @State private var draft: String?
    @State private var saving = false

    var body: some View {
        let note = model.stores.note(of: project.id)?.body
        GlassSection("How this project works", symbol: "brain", hue: .accent, index: 2) {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(
                    "The Brain tells this to every AI Session of \(project.name): new ones before your first prompt, "
                        + "running ones with your next."
                )
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
                if let draft {
                    editor(draft)
                } else {
                    reader(note)
                }
            }
        }
    }

    @ViewBuilder private func reader(_ note: String?) -> some View {
        if let note {
            Text(note).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.s3)
                .background(GlassInk.well, in: coreShape(Radius.row))
        }
        HStack(spacing: Space.s2) {
            let loaded = model.stores.memories.loaded
            Text(
                !loaded
                    ? "Loading…"
                    : note.map { "\(ProjectHow.words(in: $0)) words · also in Brain" }
                        ?? "Nothing yet. Say how branches, reviews and tests work here."
            )
            .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            Spacer(minLength: Space.s2)
            Button(note == nil ? "Write Note" : "Edit Note") { draft = note ?? "" }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                .disabled(!loaded)
                .help("Say how this project works")
        }
    }

    @ViewBuilder private func editor(_ typed: String) -> some View {
        CoreTextArea(
            nil, placeholder: "How this project works",
            text: Binding(get: { typed }, set: { draft = $0 })
        )
        .coreEscape {
            draft = nil
            return true
        }
        HStack(spacing: Space.s2) {
            Text("\(ProjectHow.words(in: typed)) words")
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary).monospacedDigit()
            Spacer(minLength: Space.s2)
            Button("Cancel") { draft = nil }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            Button("Save Note") { save(typed) }
                .buttonStyle(CoreButtonStyle(.prominent, size: .small))
                .coreShortcut(.command)
                .disabled(saving)
        }
    }

    /// The editor stays, with what was typed, when Core doesn't take it.
    private func save(_ text: String) {
        saving = true
        Task {
            if await model.saveNote(text, of: project.id) { draft = nil }
            saving = false
        }
    }
}

/// "Set Own Base…" on a repo's row: its branches on GitHub, and back to the project's. Where they can't be listed,
/// the menu says why and takes a typed name.
struct RepoBaseMenu: View {
    let project: Project
    let repo: Components.Schemas.ProjectRepo
    @Environment(ProjectsModel.self) private var model
    @State private var list = NewProjectDraft.BranchList.loading
    /// The name being typed; nil while the menu shows.
    @State private var typed: String?
    @State private var sending = false

    var body: some View {
        Group {
            if let typed {
                field(typed)
            } else {
                CoreDropdown(items: items) {
                    CoreButtonLabel(repo.baseBranch == nil ? "Set Own Base…" : "Change Base…", kind: .plain)
                }
                .help("Pick this repo’s own base branch")
            }
        }
        .task(id: repo.repoUrl) { list = await model.branchList(of: repo.repoUrl) }
    }

    private func field(_ name: String) -> some View {
        VStack(alignment: .trailing, spacing: Space.s1) {
            HStack(spacing: Space.s1h) {
                CoreTextField("", placeholder: "Branch name", text: Binding(get: { name }, set: { typed = $0 }))
                    .onSubmit { save(name) }
                    .coreEscape {
                        typed = nil
                        return true
                    }
                    .frame(width: SettingsControl.width)
                    .accessibilityLabel("Base branch of \(repo.name)")
                Button("Set Base") { save(name) }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .disabled(sending)
                    .help("Use this branch as \(repo.name)’s base")
                Button("Cancel") { typed = nil }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                    .help("Keep the base as it is")
            }
            if let words = Prefs.branchProblem(name) {
                Text(words).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.amberInk)
                    .frame(width: SettingsControl.width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var items: [CoreDropdownItem] {
        let follow = CoreDropdownItem(
            "Use the Project’s Base", symbol: "arrow.uturn.backward", enabled: repo.baseBranch != nil
        ) { set("") }
        let type = CoreDropdownItem("Type a Branch Name…", symbol: "pencil") { typed = repo.baseBranch ?? "" }
        switch list {
        case .loading:
            return [follow, CoreDropdownItem("Loading branches…", enabled: false, apart: true) {}]
        case .failed(let why):
            return [follow, type, CoreDropdownItem(why, enabled: false, apart: true) {}]
        case .loaded(_, let names):
            return [follow, type]
                + names.enumerated().map { index, branch in
                    CoreDropdownItem(branch, checked: branch == repo.baseBranch, apart: index == 0) { set(branch) }
                }
        }
    }

    /// The field stays, with the name in it, until Core takes it. Nothing typed is nothing to set: "Use the
    /// Project's Base" is how the repo's own is given up.
    private func save(_ name: String) {
        let branch = name.trimmingCharacters(in: .whitespaces)
        guard !sending, !branch.isEmpty, Prefs.branchProblem(branch) == nil else { return }
        sending = true
        Task {
            if await model.setRepoBase(project.id, repo: repo.id, to: branch), typed == name { typed = nil }
            sending = false
        }
    }

    private func set(_ branch: String) {
        Task { await model.setRepoBase(project.id, repo: repo.id, to: branch) }
    }
}
