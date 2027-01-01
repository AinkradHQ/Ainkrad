import AinkradKit
import AinkradUI
import SwiftUI

/// A machine's page (the mockup's `machineB.js`): a map strip on top (Core, its line, the machine, the projects with
/// AI Sessions on it), then its slots as branches of a tree, and a column of agents and logins and its system. Below
/// `MachinesLayout.wide` the column moves under the slots and the projects into it; below `MachinesLayout.narrow` the
/// strip shows Core as its tile alone.
struct MachinePlace: View {
    let runner: Runner
    let width: CGFloat
    @Environment(MachinesModel.self) private var model
    @Environment(UpdatesModel.self) private var updates

    private var wide: Bool { width >= MachinesLayout.wide }
    private var narrow: Bool { width < MachinesLayout.narrow }

    /// The page has appeared: the strip, the slots and the column rise in one after another.
    @State private var shown = false

    var body: some View {
        // Fills the window at its normal edge padding (the mockup's `.mB`): the strip spans the width, the column's
        // right edge lines up with the strip's.
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                strip.coreRise(shown, 0)
                if wide {
                    HStack(alignment: .top, spacing: Space.s4) {
                        slots.coreRise(shown, 1)
                        side.frame(width: MapSize.panel).coreRise(shown, 2)
                    }
                } else {
                    slots.coreRise(shown, 1)
                    side.coreRise(shown, 2)
                }
            }
            .padding(Space.s6)
        }
        .onAppear { shown = true }
    }

    // MARK: The strip

    private var strip: some View {
        let busy = model.slots(runner).busy
        let look = MapLine.look(runner, busy: busy)
        return HStack(spacing: 0) {
            CoreIconButton(symbol: "chevron.left", label: "Back to Machines (⌘[)") { model.open = nil }
                .padding(.trailing, Space.s3)
            CoreNode(compact: true, tileOnly: narrow).fixedSize()
            link(look, packets: runner.online ? busy : 0).frame(minWidth: Space.s6, maxWidth: .infinity)
            // The machine keeps its name, state and slots whole: it has the priority, the projects shrink first.
            MachineHeader(runner: runner).frame(minWidth: MapSize.headerMin, maxWidth: MapSize.headerMax)
                .layoutPriority(1)
            // Projects fan out of the machine only when the column sits beside the slots (the mockup's `.sfan`);
            // narrower, they move into the column.
            let projects = model.projects(on: runner)
            if wide && !projects.isEmpty {
                link(runner.online ? .idle : .off, packets: 0).frame(minWidth: Space.s6, maxWidth: .infinity)
                fan(Array(projects.prefix(3)), more: projects.count - 3).frame(
                    minWidth: MapSize.fan.lowerBound, maxWidth: MapSize.fan.upperBound)
            } else {
                // Nothing fans out: the machine stays in the middle of the strip, as in the mockup.
                Color.clear.frame(minWidth: Space.s6, maxWidth: .infinity, maxHeight: 1)
            }
        }
        .padding(Space.s4)
        .coreIsland()
    }

    private func link(_ look: MapLine.Look, packets: Int) -> some View {
        GeometryReader { g in
            let y = g.size.height / 2
            MapLine(from: CGPoint(x: 0, y: y), to: CGPoint(x: g.size.width, y: y), look: look, packets: packets)
        }
        .frame(height: MapSize.stripLink)
    }

    /// The projects as branches of one line (the mockup's `.sfan`): a bus down their left, a short line to each.
    private func fan(_ projects: [Project], more: Int) -> some View {
        let look: MapLine.Look = runner.online ? .idle : .off
        return VStack(alignment: .leading, spacing: Space.s1h) {
            ForEach(projects, id: \.id) { project in
                ProjectNode(project: project, runner: runner)
                    .overlay(alignment: .leading) {
                        GeometryReader { g in
                            let y = g.size.height / 2
                            MapLine(from: CGPoint(x: -Space.s4, y: y), to: CGPoint(x: 0, y: y), look: look)
                        }
                        .allowsHitTesting(false)
                    }
            }
            if more > 0 {
                Text("+\(more) more").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    .padding(.leading, Space.s2h)
            }
        }
        .padding(.leading, Space.s4)
        .background(alignment: .leading) {
            if projects.count > 1 {
                GeometryReader { g in
                    MapLine(
                        from: CGPoint(x: 1, y: Space.s6),
                        to: CGPoint(x: 1, y: g.size.height - Space.s6 - (more > 0 ? MapSize.moreLine : 0)),
                        look: look)
                }
            }
        }
    }

    private func projectNodes(_ projects: [Project], more: Int = 0) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            ForEach(projects, id: \.id) { ProjectNode(project: $0, runner: runner) }
            if more > 0 {
                Text("+\(more) more").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    .padding(.leading, Space.s2h)
            }
        }
    }

    // MARK: The slots

    private var slots: some View {
        let slots = model.slots(runner)
        return VStack(alignment: .leading, spacing: Space.s3) {
            if !runner.online {
                CoreNotice(
                    symbol: "wifi.slash", title: "\(runner.name) is offline",
                    text:
                        "Last seen \(runner.lastSeenAt.map { MachineFacts.ago($0) } ?? "never"). Its AI Sessions carry on when it reconnects. Check that it is on and has a network.",
                    tone: .caution
                )
                .padding(.bottom, Space.s1)
            } else if MachineFacts.lowMemory(runner), let memory = MachineFacts.memory(runner) {
                CoreNotice(
                    symbol: "memorychip", title: "Low memory",
                    text:
                        "\(runner.name) has \(memory) of memory, so AI Sessions may be slow. One slot at a time works best.",
                    tone: .caution
                )
                .padding(.bottom, Space.s1)
            }
            if let short = MachineFacts.shortOfMemory(runner) {
                CoreNotice(
                    symbol: "memorychip", title: short,
                    text:
                        "AI Sessions on \(runner.name) get slow. New ones go to another machine when one is free; stop one here to give it room.",
                    tone: .caution)
            }
            if runner.online, MachineFacts.lacksGh(runner) {
                let line = MachineFacts.installGh(runner.platform)
                CoreNotice(
                    symbol: "exclamationmark.triangle", title: "gh isn’t installed on \(runner.name)",
                    text:
                        "AI Sessions here can’t open pull requests or read CI without GitHub’s gh. Install it on \(runner.name) with: \(line)",
                    tone: .caution
                ) {
                    Button("Copy Line") {
                        CoreClipboard.copy(line)
                        model.showToast(ToastItem("Copied: \(line)"))
                    }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .help("Copy “\(line)” to run on \(runner.name)")
                }
                .padding(.bottom, Space.s1)
            }
            heading("Slots", slots.total.map { "\(MachineFacts.plural($0, "AI Session")) at once" + free(slots) } ?? "")
            Tree(inset: Space.s8 + Space.s1, trunk: MapSize.pageBranch - 1, tail: MapSize.pageTail) {
                ForEach(slots.running, id: \.id) { SlotBranch(runner: runner, session: $0) }
                // Free slots share one row: "4 slots free".
                if !runner.online || (slots.free ?? 0) > 0 {
                    SlotBranch(runner: runner, session: nil, free: slots.free ?? 0)
                }
            }
            if !slots.ready.isEmpty {
                heading(runner.online ? "Ready" : "Waiting for \(runner.name)", "Not using a slot")
                    .padding(.top, Space.s2)
                Tree(inset: Space.s8 + Space.s1, trunk: MapSize.pageBranch - 1, tail: MapSize.pageTail) {
                    ForEach(slots.ready, id: \.id) { SlotBranch(runner: runner, session: $0, waiting: true) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func free(_ slots: SlotCount) -> String {
        guard runner.online, let free = slots.free else { return "" }
        return free == 0 ? " · every slot busy" : " · \(free) free"
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Text(title).coreFont(size: MacTextSize.title, weight: .semibold).foregroundStyle(GlassInk.primary)
                .accessibilityAddTraits(.isHeader)
            Text(detail).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
        }
    }

    // MARK: The column

    private var side: some View {
        let kind = MachineKind(platform: runner.platform, memoryMb: runner.memoryMb)
        let system = MachineFacts.system(runner.platform)
        let ready = model.agents(of: runner).count(where: \.ready)
        return VStack(alignment: .leading, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: Space.s1) {
                // The count beside the heading: at the far end it read as belonging to nothing (2026-12-25 walk).
                HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                    Text("Agents and logins").coreFont(size: MacTextSize.body, weight: .semibold)
                    Text(
                        runner.online
                            ? "\(ready) of \(runner.agents.count) ready"
                            : "as of \(runner.lastSeenAt.map { MachineFacts.ago($0) } ?? "its last hello")"
                    ).coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary)
                }
                if runner.agents.isEmpty { NoAgentsLine(runner: runner) }
                ForEach(model.agents(of: runner), id: \.id) {
                    AgentRow(agent: $0, runner: runner, place: .page(online: runner.online))
                }
            }
            MachineUpdateSection(runner: runner)
            VStack(alignment: .leading, spacing: 0) {
                Text("System").coreFont(size: MacTextSize.body, weight: .semibold).padding(.bottom, Space.s1)
                InfoRow("Kind", kind.word)
                InfoRow("System", system.os)
                InfoRow("Architecture", system.arch.isEmpty ? "Unknown" : system.arch)
                if let memory = MachineFacts.memory(runner) { InfoRow("Memory", memory) }
                InfoRow("Runner", updates.versionLine(runner))
                InfoRow("Last seen", runner.online ? "Now" : runner.lastSeenAt.map { MachineFacts.ago($0) } ?? "Never")
                if let joined = model.joined(runner) {
                    InfoRow("Joined", joined.formatted(.dateTime.day().month()))
                }
                InfoRow("Machine ID", runner.id).help("Select and press ⌘C to copy")
            }
            let projects = model.projects(on: runner)
            // In the column whenever the strip has no fan for it: below 1100, or when no project runs here at all.
            if !wide || projects.isEmpty {
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack {
                        Text("Projects with AI Sessions here").coreFont(size: MacTextSize.body, weight: .semibold)
                        Spacer()
                        Text(projects.isEmpty ? "None" : "\(projects.count)").coreFont(size: MacTextSize.detail)
                            .foregroundStyle(GlassInk.tertiary)
                    }
                    if projects.isEmpty {
                        Text("No AI Session has run here yet.")
                            .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    } else {
                        projectNodes(projects)
                    }
                }
            }
        }
        .foregroundStyle(GlassInk.primary)
        .padding(.horizontal, Space.s4).padding(.vertical, Space.s3h)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreIsland()
    }
}

/// The machine in the strip: its kind, name, state and system, its slot lights, and the ••• menu.
private struct MachineHeader: View {
    let runner: Runner
    @Environment(MachinesModel.self) private var model
    @Environment(\.machineSpace) private var space
    /// Rename… turns the name into a field (the mockup's inline rename): Return saves, Esc cancels.
    @State private var name = ""
    @FocusState private var naming: Bool

    private var renaming: Bool { model.renaming?.id == runner.id }

    var body: some View {
        let slots = model.slots(runner)
        HStack(alignment: .top, spacing: Space.s3) {
            IconTile(
                MachineKind(platform: runner.platform, memoryMb: runner.memoryMb).symbol, hue: .slate,
                size: Space.s8 + Space.s2)
            VStack(alignment: .leading, spacing: Space.s1h) {
                if renaming {
                    CoreTextField("", placeholder: runner.name, text: $name).focused(by: $naming)
                        .frame(maxWidth: MapSize.renameField)
                        .onSubmit(save)
                        .task {
                            // The ••• menu is still closing and would take the focus back: let it finish first.
                            name = runner.name
                            await Task.yield()
                            naming = true
                        }
                        .onChange(of: naming) { if !naming { model.renaming = nil } }
                        .help("Return saves, Esc cancels")
                } else {
                    Text(runner.name).coreFont(size: MacTextSize.large, weight: .semibold)
                        .foregroundStyle(GlassInk.primary).lineLimit(1).accessibilityAddTraits(.isHeader)
                }
                // The state, then the system on the same line when it fits, else wrapped under it; unknown parts
                // left out.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) {
                        MachineState(runner: runner).fixedSize()
                        system.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: Space.half) {
                        MachineState(runner: runner)
                        system.lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: Space.s2h) {
                    SlotLights(runner: runner, slots: slots)
                    Text(MachineFacts.busyLine(runner, slots: slots)).coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.secondary).lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: Space.s2)
            CoreDropdown(items: menu) {
                Image(systemName: "ellipsis").coreFont(size: MacTextSize.body, weight: .medium)
                    .foregroundStyle(GlassInk.secondary)
                    .frame(width: MacSize.controlMd, height: MacSize.controlMd)
                    .contentShape(coreShape(Radius.control))
            }
            .help("More: Rename, Remove Machine")
        }
        .padding(Space.s3)
        .background(GlassInk.well, in: coreShape(Radius.cardMac))
        // The map's node for this machine grows into this one when the page opens, and back.
        .machineMatch(runner.id, in: space)
    }

    /// Return: a new, non-empty name renames (with its toast); an empty or unchanged one just closes the field.
    private func save() {
        guard renaming else { return }
        model.renaming = nil
        Task { await model.rename(runner, to: name) }
    }

    private var system: some View {
        let parts = [MachineFacts.platformLine(runner.platform), runner.version.map { "runner \($0)" }]
        return Text(parts.compactMap { $0 }.joined(separator: " · ")).coreFont(size: MacTextSize.detail)
            .foregroundStyle(GlassInk.secondary)
    }

    private var menu: [CoreDropdownItem] {
        [
            CoreDropdownItem("Rename…", symbol: "pencil") { model.renaming = runner },
            CoreDropdownItem("Remove Machine…", symbol: "trash", destructive: true) { model.removing = runner },
        ]
    }
}

/// A project with AI Sessions on this machine: opens it in Projects.
private struct ProjectNode: View {
    let project: Project
    let runner: Runner
    @Environment(MachinesModel.self) private var model

    var body: some View {
        let sessions = model.stores.sessions.records.filter {
            $0.projectId == project.id && $0.runnerId == runner.id && $0.archived != true
        }
        let need = sessions.count { $0.state == .asking }
        let working = sessions.count { $0.state.isRunning }
        Button {
            model.openProject(project.id)
        } label: {
            HStack(spacing: Space.s2h) {
                ProjectArt(id: project.id, drifts: false).frame(width: MacSize.controlMd, height: MacSize.controlMd)
                    .clipShape(coreShape(Radius.chip))
                VStack(alignment: .leading, spacing: 0) {
                    Text(project.name).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                        .foregroundStyle(GlassInk.primary)
                    HStack(spacing: Space.s1) {
                        if need > 0 { Text("\(need) needs you").foregroundStyle(GlassInk.amberInk) }
                        if need > 0 && working > 0 { Text("·").foregroundStyle(GlassInk.tertiary) }
                        if working > 0 || need == 0 {
                            Text(
                                working > 0 ? "\(working) working" : MachineFacts.plural(project.repoList.count, "repo")
                            )
                            .foregroundStyle(GlassInk.secondary)
                        }
                    }
                    .coreFont(size: MacTextSize.detail).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.s2h).padding(.vertical, Space.s2)
            .background(GlassInk.well, in: coreShape(Radius.cardMac))
            .contentShape(coreShape(Radius.cardMac))
        }
        .buttonStyle(.plain)
        .help("Open \(project.name) in Projects")
    }
}

/// One slot as a branch: its light, the session (state word, title, what it does) and Answer… or Open; or Free.
private struct SlotBranch: View {
    let runner: Runner
    let session: Session?
    var waiting = false
    var free = 0
    @Environment(MachinesModel.self) private var model

    var body: some View {
        HStack(spacing: Space.s3) {
            // A slot shows its light; a session that holds no slot, a small square in its state's colour.
            if waiting {
                StatusDot(color: runner.online ? GlassInk.slate : GlassInk.tertiary, size: StatusDot.small)
            } else {
                coreShape(3).fill(light).frame(width: MapSize.light.width, height: MapSize.light.height)
            }
            VStack(alignment: .leading, spacing: Space.half) {
                if let session {
                    HStack(spacing: Space.s2) {
                        if !waiting {
                            Text(MachineFacts.stateWord(session.state)).fontWeight(.semibold)
                                .foregroundStyle(session.state == .asking ? GlassInk.amberInk : GlassInk.live)
                        }
                        Text(session.title).fontWeight(.semibold).foregroundStyle(GlassInk.primary).lineLimit(1)
                    }
                    .coreFont(size: MacTextSize.body)
                    Text(detail(session)).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                        .lineLimit(1)
                } else {
                    Text(runner.online ? "\(MachineFacts.plural(free, "slot")) free" : "Offline")
                        .coreFont(size: MacTextSize.body, weight: .semibold)
                        .foregroundStyle(GlassInk.secondary)
                    Text(
                        runner.online
                            ? "A new AI Session starts at once" : "Takes AI Sessions again when \(runner.name) is back"
                    )
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                }
            }
            Spacer(minLength: Space.s2)
            if let session {
                if session.state == .asking {
                    Button("Answer…") { model.openSession(session.id) }
                        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                } else {
                    CoreIconButton(symbol: "arrow.up.forward.app", label: "Open this AI Session") {
                        model.openSession(session.id)
                    }
                }
            }
        }
        .padding(.horizontal, Space.s3).padding(.vertical, Space.s2h)
        .frame(minHeight: MapSize.slotRow)
        .coreIsland(radius: Radius.cardMac)
        .coreHoverLift()
        .mapBranch(
            session.map { $0.state.isRunning } == true ? .live : .idle, length: MapSize.pageBranch,
            packets: session.map { $0.state.isRunning } == true ? 1 : 0)
    }

    private var light: Color {
        guard runner.online, let session, !waiting else { return GlassInk.track }
        return session.state == .asking ? GlassInk.amber : GlassInk.live
    }

    private func detail(_ session: Session) -> String {
        let project = model.stores.projects[session.projectId]?.name
        let agent = model.stores.agentName(session)
        let ago = MachineFacts.ago(session.updatedAt)
        // Asking: how long it has waited ("waiting 22 min", "waiting under a minute"), as the Projects rows say it.
        // Offline: what it waits for comes first (the mockup's `waitBranch`); a working one has no time.
        if !runner.online {
            return (["Waits for \(runner.name)", project, agent].compactMap { $0 }).joined(separator: " · ")
        }
        let when: String? =
            session.state == .asking
            ? "waiting \(BranchWords.span(session.updatedAt))" : session.state.isRunning ? nil : ago
        // Working: what it is doing right now leads (the mockup's "Updating the search box in web · …").
        let step = session.state == .working ? session.step?.trimmingCharacters(in: .whitespaces) : nil
        return [step?.isEmpty == false ? step : nil, project, agent, when].compactMap { $0 }.joined(separator: " · ")
    }
}
