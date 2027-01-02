import AinkradKit
import AinkradUI
import SwiftUI

/// Under the start box: what the next AI Session in this project will use — its branch prefix, how its pull
/// requests open, whether it is told how the project works — and where to change them.
struct SessionStartValues: View {
    let project: Project
    @Environment(SessionsModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            CoreFlow(spacing: Space.s1h, lineSpacing: Space.s1h) {
                // On a picked branch the session goes on with it and names no new one by itself.
                if model.draft.start(in: project) == nil {
                    let prefix = ProjectHow.prefix(of: project, model.defaults)
                    CoreChip(Self.branches(prefix), symbol: "arrow.triangle.branch")
                }
                CoreChip(Self.drafts(ProjectHow.drafts(of: project, model.defaults)), symbol: "arrow.triangle.pull")
                if model.stores.note(of: project.id) != nil {
                    Button {
                        model.openProjectSettings(project.id)
                    } label: {
                        CoreChip("Told how \(project.name) works", symbol: "brain")
                    }
                    .buttonStyle(CoreQuietPressStyle())
                    .help("Read what this AI Session will be told about \(project.name)")
                }
            }
            Button("Change in Project Settings") { model.openProjectSettings(project.id) }
                .buttonStyle(CoreButtonStyle(.plain, size: .small))
                .help("Open \(project.name)’s settings")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func branches(_ prefix: String) -> String {
        prefix.isEmpty ? "Branches named as the repo does" : "New branches start \(prefix)"
    }

    static func drafts(_ drafts: Bool) -> String {
        drafts ? "Pull requests open as drafts" : "Pull requests open ready"
    }
}
