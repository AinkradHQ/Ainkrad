import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// Project Settings (the rail's gear, ⌘4; the mockup names it "name, machine, repos" and draws no page, so it is a plain
/// settings form): the name, the machine its AI Sessions run on, its repos with their default branches, and Delete.
struct ProjectSettingsPage: View {
    let project: Project
    @Environment(ProjectsModel.self) private var model
    @State private var name = ""

    var body: some View {
        let repos = project.repoList
        Island("Project Settings", fill: true) {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: Space.s4) {
                HStack(alignment: .bottom, spacing: Space.s2) {
                    CoreTextField("Name", placeholder: project.name, text: $name).onSubmit(rename)
                    Button("Rename", action: rename)
                        .buttonStyle(CoreButtonStyle(.secondary))
                        .disabled(!canRename)
                        .help("Give the project this name")
                }
                CoreSelect("Machine", selection: machine, options: machines)
                    .help("The machine new AI Sessions of this project run on")
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        GroupLabel("Repos", count: repos.count, caution: false)
                        Spacer(minLength: Space.s2)
                        Button {
                            model.startAddRepo(project)
                        } label: {
                            Label("Add Repo…", systemImage: "plus")
                        }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .help("Add another GitHub repo to this project")
                    }
                    ForEach(repos, id: \.id) { repo in row(repo, removable: repos.count > 1) }
                }
                Button("Delete Project…") { model.page.deleting = true }
                    .buttonStyle(CoreButtonStyle(.quietDanger))
                    .help("Delete this project. Its AI Sessions are kept, and its repos stay on GitHub.")
            }
            .frame(maxWidth: SettingsLayout.width, alignment: .leading)
            .padding(.horizontal, Space.s2)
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
        WorkRow(title: repo.name, showsActions: true) {
            Image(systemName: "shippingbox").foregroundStyle(GlassInk.secondary).accessibilityHidden(true)
        } sub: {
            Text("\(Project.fullName(repo.repoUrl)) · default branch \(repo.defaultBranch ?? "from GitHub")")
        } actions: {
            if removable {
                Button("Remove…") { model.page.removing = repo }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                    .help("Remove this repo from the project…")
            }
        }
    }
}

private enum SettingsLayout {
    static let width: CGFloat = 560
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
