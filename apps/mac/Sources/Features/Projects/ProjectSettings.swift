import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// Project Settings (the rail's gear, ⌘4). The mockup draws no page, so it is the app's own Settings look: one card per
/// setting (icon, title, a line on what it does, its control), the repos as rows, and Delete on its own card.
struct ProjectSettingsPage: View {
    let project: Project
    @Environment(ProjectsModel.self) private var model
    @State private var name = ""

    var body: some View {
        let repos = project.repoList
        CoreIsland("Project Settings", fill: true) {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: Space.s3) {
                GlassSection(
                    "Name", sub: "What the gallery, this page and AI Sessions call the project.", symbol: "pencil",
                    hue: .accent, index: 0
                ) {
                    Button("Rename", action: rename)
                        .buttonStyle(CoreButtonStyle(canRename ? .prominent : .secondary, size: .small))
                        .disabled(!canRename)
                        .help("Give the project this name")
                } content: {
                    CoreTextField("", placeholder: project.name, text: $name).onSubmit(rename)
                }
                GlassSection(
                    "Machine", sub: "Where its AI Sessions run, with a worktree of each repo.",
                    symbol: "desktopcomputer", hue: .accent, index: 1
                ) {
                    CoreSelect(nil, selection: machine, options: machines)
                        .frame(width: SettingsLayout.picker)
                        .help("The machine new AI Sessions of this project run on")
                } content: {
                    EmptyView()
                }
                GlassSection(
                    "Repos", sub: "An AI Session gets all of them, side by side, each on its own branch.",
                    symbol: "shippingbox", hue: .accent, index: 2
                ) {
                    SectionAction("Add Repo…", symbol: "plus") { model.startAddRepo(project) }
                        .help("Add another GitHub repo to this project")
                } content: {
                    VStack(spacing: Space.s1) {
                        ForEach(repos, id: \.id) { repo in row(repo, removable: repos.count > 1) }
                    }
                }
                GlassSection(
                    "Delete Project", sub: "Its AI Sessions are kept, and its repos stay on GitHub.", symbol: "trash",
                    hue: .red, index: 3
                ) {
                    Button("Delete Project…") { model.page.deleting = true }
                        .buttonStyle(CoreButtonStyle(.quietDanger, size: .small))
                        .help("Delete this project")
                } content: {
                    EmptyView()
                }
            }
            .frame(maxWidth: SettingsLayout.width, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: project.name, initial: true) { name = project.name }
    }

    private var canRename: Bool {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !typed.isEmpty && typed != project.name
    }

    private func rename() {
        guard canRename else { return }
        Task { await model.rename(project.id, to: name) }
    }

    private var machine: Binding<String> {
        Binding {
            project.runnerId ?? ""
        } set: { id in
            guard !id.isEmpty, id != project.runnerId else { return }
            Task { await model.setMachine(project.id, runner: id) }
        }
    }

    private var machines: [CoreSelectOption<String>] {
        let runners = model.stores.runners.records
        var options = runners.map { CoreSelectOption($0.id, $0.name, note: $0.online ? nil : "offline") }
        if project.runnerId == nil { options.insert(CoreSelectOption("", "No machine yet"), at: 0) }
        return options
    }

    private func row(_ repo: Components.Schemas.ProjectRepo, removable: Bool) -> some View {
        CoreRow(
            repo.name,
            subtitle: "\(Project.fullName(repo.repoUrl)) · default branch \(repo.defaultBranch ?? "from GitHub")",
            symbol: "shippingbox"
        ) {
            if removable {
                Button("Remove…") { model.page.removing = repo }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                    .help("Remove \(repo.name) from the project…")
            }
        }
    }
}

private enum SettingsLayout {
    /// The cards' width, as the app's Settings pages.
    static let width: CGFloat = 640
    static let picker: CGFloat = 240
}

/// Reconnect GitHub… (audit 4.3.6): Core asks GitHub for a device code; the sheet shows it with Copy and Open GitHub,
/// waits while Core waits for GitHub, and says why when it fails. Signed in, it closes and the facts are asked again.
struct GitHubSignInSheet: View {
    @Environment(ProjectsModel.self) private var model

    var body: some View {
        CoreSheet("Sign In to GitHub", symbol: "person.badge.key") {
            switch model.signIn {
            case .starting, nil:
                HStack(spacing: Space.s2) {
                    ProgressView().controlSize(.small)
                    Text("Asking GitHub for a code…")
                }
            case .code(let code, _):
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("Open GitHub and type this code. Core signs in for every computer paired with it.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: Space.s3) {
                        Text(code).coreFont(size: MacTextSize.large, weight: .semibold, design: .monospaced)
                            .foregroundStyle(GlassInk.primary).textSelection(.enabled)
                        Button("Copy") { CoreClipboard.copy(code) }
                            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                            .help("Copy the code")
                    }
                    HStack(spacing: Space.s2) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for GitHub…").foregroundStyle(GlassInk.secondary)
                    }
                }
            case .failed(let why):
                Text(why).foregroundStyle(GlassInk.amberInk).fixedSize(horizontal: false, vertical: true)
            }
        } footer: {
            Button("Cancel") { model.signIn = nil }
                .buttonStyle(CoreButtonStyle(.secondary))
                .coreShortcut(.cancel)
            switch model.signIn {
            case .code(_, let link?):
                Button("Open GitHub") { NSWorkspace.shared.open(link) }
                    .buttonStyle(CoreButtonStyle(.prominent))
                    .coreShortcut(.primary)
            case .failed:
                Button("Try Again") { Task { await model.signInToGitHub() } }
                    .buttonStyle(CoreButtonStyle(.prominent))
                    .coreShortcut(.primary)
            default:
                EmptyView()
            }
        }
    }
}
