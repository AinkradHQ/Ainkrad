import AinkradKit
import AinkradUI
import SwiftUI

/// Project Settings' two cards on tools: what the project's AI Sessions need, and which connected machines have it.
/// None with a Core that sends no needs: it would drop what was ticked.
struct ProjectNeedsSections: View {
    let project: Project

    var body: some View {
        if project.needs != nil { ProjectNeedsCards(project: project).id(project.id) }
    }

    /// Where the list comes from, as the card says it.
    static func source(of project: Project) -> String {
        if project.needsOwn == true { return "You set these" }
        if project.needsRead?.isEmpty != false { return "Nothing read from its repos yet" }
        let repos = project.repoList.count
        return repos == 1 ? "Read from its repo" : "Read from its \(repos) repos"
    }
}

/// The list as ticked, ahead of Core's answer, so a second tick starts from the first and not from the last saved list.
struct NeedsEdit {
    private(set) var list: [String]?
    private var waiting = 0

    mutating func sent(_ list: [String]) {
        self.list = list
        waiting += 1
    }

    /// Once the last save answered, the saved list is the truth again.
    mutating func answered() {
        waiting -= 1
        if waiting == 0 { list = nil }
    }
}

private struct ProjectNeedsCards: View {
    let project: Project
    @Environment(ProjectsModel.self) private var model
    @State private var edit = NeedsEdit()
    /// The last save sent: the next one waits for it, so Core takes the ticks in order.
    @State private var saving: Task<Void, Never>?

    var body: some View {
        let needs = edit.list ?? project.toolNeeds
        GlassSection("What it needs", symbol: "wrench.and.screwdriver", hue: .accent, index: 4) {
            Text(ProjectNeedsSections.source(of: project)).coreFont(size: MacTextSize.meta)
                .foregroundStyle(GlassInk.tertiary)
        } content: {
            VStack(alignment: .leading, spacing: Space.s2) {
                CoreFlow(spacing: Space.s1h, lineSpacing: Space.s1h) {
                    ForEach(needs, id: \.self) { chip($0) }
                    CoreDropdown(items: menu(needs), searchable: false) {
                        CoreChip("Edit…", symbol: "plus")
                    }
                    .help("Add or remove a tool")
                }
                Text("New AI Sessions go to a machine that has all of these. Git is always needed.")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        GlassSection("Machines", symbol: "desktopcomputer", hue: .accent, index: 5) {
            let connected = MachineFacts.sorted(model.stores.runners.records).filter(\.online)
            VStack(spacing: Space.s1) {
                if connected.isEmpty {
                    Text("No machine is connected.").coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(connected, id: \.id) { row($0, needs) }
            }
        }
    }

    private func chip(_ tool: String) -> some View {
        let name = MachineTools.name(tool)
        let added = project.needsRead.map { !$0.contains(tool) } == true
        return CoreChip(added ? "\(name) · you added it" : name)
            .help("AI Sessions of \(project.name) go to a machine that has \(name)")
    }

    private func menu(_ needs: [String]) -> [CoreDropdownItem] {
        let read = project.needsRead ?? []
        let readWords = read.isEmpty ? "nothing" : read.map(MachineTools.name).joined(separator: ", ")
        let tools = MachineTools.all.filter { $0 != "git" }.map { tool in
            CoreDropdownItem(MachineTools.name(tool), checked: needs.contains(tool)) {
                save(MachineTools.toggled(tool, in: needs))
            }
        }
        let reset = CoreDropdownItem(
            "Use What the Repos Say", symbol: "arrow.uturn.backward",
            enabled: project.needsOwn == true || edit.list != nil,
            note: "Read from the repos: \(readWords)", apart: true
        ) { save(nil) }
        return tools + [reset]
    }

    /// Saves the whole list; nil follows what the repos say again.
    private func save(_ needs: [String]?) {
        edit.sent(needs ?? (project.needsRead ?? []).filter { $0 != "git" })
        let previous = saving
        saving = Task {
            await previous?.value
            await model.setNeeds(project.id, to: needs)
            edit.answered()
        }
    }

    private func row(_ runner: Runner, _ needs: [String]) -> some View {
        let lacking = MachineTools.lacks(needs, tools: runner.tools)
        let says =
            runner.tools == nil
            ? "Doesn’t say which tools it has"
            : lacking.isEmpty ? "Has everything it needs" : MachineTools.missing(lacking)
        return CoreRow(runner.name, subtitle: says, symbol: "desktopcomputer") {
            if !lacking.isEmpty {
                CoreChip("Missing \(lacking.count)", symbol: "exclamationmark.triangle", tone: .caution)
            } else if runner.tools != nil {
                CoreChip("Ready", symbol: "checkmark")
            }
        }
    }
}

extension ProjectsModel {
    /// Saves the tools a project needs; nil follows what its repos say again.
    func setNeeds(_ project: String, to needs: [String]?) async {
        // The client's JSON leaves a nil out, so "follow the repos again" goes as `needs_own: false`.
        let own: Bool? = needs == nil ? false : nil
        await send { core throws(CoreError) in
            let updated = try await core.call {
                try await $0.updateProject(path: .init(id: project), body: .json(.init(needs: needs, needsOwn: own)))
                    .ok.body.json
            }
            stores.projects.upsert(updated)
        }
    }
}
