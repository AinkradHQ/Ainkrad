import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// Projects (Ahmed, 2026-12-12, the approved mockup `Designs/rebuild/projects`): a gallery of cards, three, two or one to
/// a row as the window narrows, the search and New Project… in the header, and a project's page once one is opened.
/// Its own find key (⌥⌘F, as AI Sessions) works only while its window has focus; ⌘F stays full screen.
struct ProjectsScreen: View {
    @Environment(ProjectsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @FocusState private var searchFocused: Bool
    @State private var width: CGFloat = 0

    var body: some View {
        Group {
            if let id = model.open, let project = model.stores.projects[id] {
                ProjectPage(project: project)
            } else if model.stores.projects.loaded && model.stores.projects.records.isEmpty {
                empty
            } else {
                gallery
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        .background { keys }
        .sheet(isPresented: sheetShown) { NewProjectSheet() }
        .onChange(of: shell.newProjectRequest, initial: true) { model.answerNewProject(shell.newProjectRequest) }
    }

    // MARK: Gallery

    private var gallery: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s5) {
                header
                let shown = model.shown
                if shown.isEmpty && !model.query.isEmpty {
                    Text("No project matches “\(model.query)”.").coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary).frame(maxWidth: .infinity)
                        .padding(.vertical, Space.s5)
                }
                grid(shown)
            }
            .padding(Space.s6)
        }
        .scrollIndicators(.automatic)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: Space.s2) {
                title
                Spacer(minLength: Space.s4)
                search.frame(width: GalleryLayout.searchWidth)
                newButton
            }
            VStack(alignment: .leading, spacing: Space.s3) {
                title
                HStack(spacing: Space.s2) {
                    search
                    newButton
                }
            }
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: Space.s1 / 2) {
            Text("Projects").coreFont(size: MacTextSize.greeting, weight: .semibold).accessibilityAddTraits(.isHeader)
            Text(subtitle).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
        }
    }

    private var search: some View {
        CoreSearchField(
            "Find a project", text: Bindable(model).query, keys: "⌥⌘F", focus: $searchFocused, height: MacSize.controlLg
        )
        .help("Find a project by name or repo (⌥⌘F)")
    }

    private var newButton: some View {
        Button {
            shell.run(.newProject)
        } label: {
            Label("New Project…", systemImage: "plus")
        }
        .buttonStyle(CoreButtonStyle(.prominent, size: .large))
        .environment(\.coreKeycap, ShellShortcut.newProject.keys)
        .fixedSize()
        .help("Make a project from one or more GitHub repos (\(ShellShortcut.newProject.keys))")
    }

    /// "5 projects · 2 need you · 3 working", or "All quiet".
    private var subtitle: String {
        let all = model.stores.projects.records
        let sessions = model.stores.sessions.records.filter { $0.archived != true }
        let need = sessions.count(where: \.needsYou)
        let working = sessions.count { $0.state.isRunning }
        let parts = [
            need > 0 ? "\(need) need\(need == 1 ? "s" : "") you" : nil, working > 0 ? "\(working) working" : nil,
        ].compactMap { $0 }
        let count = all.count == 1 ? "1 project" : "\(all.count) projects"
        return ([count] + (parts.isEmpty ? ["All quiet"] : parts)).joined(separator: " · ")
    }

    private var columns: Int {
        width >= GalleryLayout.threeColumns ? 3 : width >= GalleryLayout.twoColumns ? 2 : 1
    }

    /// Rows of equal height: every card in a row as tall as its tallest.
    private func grid(_ projects: [Project]) -> some View {
        let cells = projects.map { Cell.project($0) } + [.new]
        let rows = stride(from: 0, to: cells.count, by: columns).map {
            Array(cells[$0..<min($0 + columns, cells.count)])
        }
        // ponytail: a plain Grid, not lazy: tens of projects at most; switch to LazyVGrid if hundreds show.
        return Grid(horizontalSpacing: Space.s4, verticalSpacing: Space.s4) {
            ForEach(rows.indices, id: \.self) { r in
                GridRow {
                    ForEach(0..<columns, id: \.self) { c in
                        if c < rows[r].count {
                            cell(rows[r][c], index: r * columns + c).frame(maxHeight: .infinity, alignment: .top)
                        } else {
                            Color.clear.gridCellUnsizedAxes(.vertical)
                        }
                    }
                }
            }
        }
    }

    private enum Cell {
        case project(Project)
        case new
    }

    @ViewBuilder private func cell(_ cell: Cell, index: Int) -> some View {
        switch cell {
        case .project(let project): ProjectCard(project: project, index: index)
        case .new: NewProjectCard(index: index) { shell.run(.newProject) }
        }
    }

    // MARK: Empty

    private var empty: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            Text("Projects").coreFont(size: MacTextSize.greeting, weight: .semibold).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ProjectArt(id: "your-first-project").frame(height: GalleryLayout.emptyArt)
                    .clipShape(coreShape(Radius.cardMac))
                VStack(spacing: Space.s3) {
                    IconTile(Route.projects.symbol, hue: .slate, size: Space.s8 + Space.s3)
                    Text("No projects yet").coreFont(size: MacTextSize.title, weight: .semibold)
                    Text(
                        "A project is one or more GitHub repos Core works on together. Its AI Sessions, branches and pull requests gather in one place."
                    )
                    .foregroundStyle(GlassInk.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    newButton
                }
                .padding(Space.s6)
            }
            .padding(Space.s3)
            .frame(maxWidth: GalleryLayout.emptyWidth)
            .coreIsland()
            .frame(maxWidth: .infinity)
            .padding(.top, Space.s8)
        }
        .padding(Space.s6)
    }

    // MARK: Keys

    private var sheetShown: Binding<Bool> {
        Binding {
            model.draft != nil
        } set: {
            if !$0 { model.draft = nil }
        }
    }

    private var focused: Bool { shell.route == .projects && shell.stripInFront }

    /// Window-scoped shortcuts as hidden buttons: they act only while this window is the focused one.
    private var keys: some View {
        Button("Find a Project") {
            model.open = nil
            searchFocused = true
        }
        .keyboardShortcut("f", modifiers: [.command, .option])
        .disabled(!focused)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The gallery's sizes (the mockup's `.grid` and `.ghead`).
enum GalleryLayout {
    /// The screen's width from which three, then two cards fit a row.
    static let threeColumns: CGFloat = 1200
    static let twoColumns: CGFloat = 760
    static let searchWidth: CGFloat = 220
    static let art: CGFloat = 150
    static let emptyArt: CGFloat = 180
    static let emptyWidth: CGFloat = 520
    static let newCardHeight: CGFloat = 250
}
