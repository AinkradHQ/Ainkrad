import AinkradKit
import SwiftUI

/// The menu bar's Project menu as the App passes it in.
struct ProjectMenuState: Equatable {
    /// The project whose page is in front, and the section it shows.
    let project: String?
    let section: ProjectSection?

    @MainActor init(_ model: ProjectsModel, inFront: Bool) {
        project = inFront ? model.open.flatMap { model.stores.projects[$0]?.id } : nil
        section = project == nil ? nil : model.page.section
    }
}

/// The Project menu: the open project page's sections and its ••• actions.
struct ProjectCommands: Commands {
    let projects: ProjectsModel
    let state: ProjectMenuState

    var body: some Commands {
        CommandMenu("Project") {
            ForEach(ProjectSection.allCases, id: \.self) { section in
                Toggle(
                    section.title,
                    isOn: Binding(get: { state.section == section }, set: { _ in projects.page.section = section })
                )
                .keyboardShortcut(shortcut(KeyEquivalent(section.key)))
            }
            .disabled(state.project == nil)
            Button("Back to Projects") { projects.open = nil }.keyboardShortcut(shortcut("["))
                .disabled(state.project == nil)
            Divider()
            Button("Rename…") { projects.page.renaming = true }.disabled(state.project == nil)
            Button("Add Repo…") { if let project { projects.startAddRepo(project) } }.disabled(state.project == nil)
            Divider()
            Button("Delete Project…") { projects.page.deleting = true }.disabled(state.project == nil)
        }
    }

    private var project: Project? { state.project.flatMap { projects.stores.projects[$0] } }

    /// The page's keys show only while it is in front: ⌘1…⌘4 open AI Sessions elsewhere.
    private func shortcut(_ key: KeyEquivalent) -> KeyboardShortcut? {
        state.project == nil ? nil : KeyboardShortcut(key, modifiers: .command)
    }
}
