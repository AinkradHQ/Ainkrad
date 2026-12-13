import AinkradKit
import AinkradUI
import SwiftUI

/// A project's page until its real one arrives (P6): its mark, its name and its repos, and the way back to the gallery.
struct ProjectPlaceholderPage: View {
    let project: Project
    @Environment(ProjectsModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            Button {
                model.open = nil
            } label: {
                Label("Projects", systemImage: "chevron.left")
            }
            .buttonStyle(CoreButtonStyle(.plain, size: .small))
            .keyboardShortcut("[", modifiers: .command)
            .help("Back to all projects (⌘[)")
            HStack(spacing: Space.s3) {
                ProjectArt(id: project.id, drifts: false).frame(width: Mark.side, height: Mark.side)
                    .clipShape(coreShape(Radius.control))
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(project.name).coreFont(size: MacTextSize.greeting, weight: .semibold)
                        .accessibilityAddTraits(.isHeader)
                    Text(project.repoList.count == 1 ? "1 repo" : "\(project.repoList.count) repos")
                        .foregroundStyle(GlassInk.secondary)
                }
            }
            VStack(alignment: .leading, spacing: Space.s2) {
                ForEach(project.repoList, id: \.id) { repo in
                    HStack(spacing: Space.s2) {
                        RepoChip(name: repo.name, help: repo.repoUrl)
                        Text(Project.fullName(repo.repoUrl)).foregroundStyle(GlassInk.secondary)
                        if let branch = repo.defaultBranch {
                            Text("· \(branch)").coreFont(size: MacTextSize.body, design: .monospaced)
                                .foregroundStyle(GlassInk.tertiary)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private enum Mark {
    static let side: CGFloat = 48
}
