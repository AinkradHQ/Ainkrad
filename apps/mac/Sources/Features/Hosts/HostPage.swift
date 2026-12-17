import AinkradUI
import SwiftUI

/// A host's page (the mockup's `hostPage`), made of the shelf's glass tiles so it reads as Hosts: "‹ Hosts / group"
/// (⌘[ or Esc goes back), the header the tile morphed into (mark, name, address, state, chips, and Connect with the
/// machine it runs from), the tab row (Overview now; Files, Tunnels, Health and Commands join it later), and the
/// Overview's cards: three columns at 1400, two at 900, one at 640.
struct HostPage: View {
    let host: HostItem
    let width: TerminalWidth
    let morph: Namespace.ID?
    @Environment(HostsModel.self) private var model
    @State private var tab = HostTab.overview
    @State private var shown = false

    enum HostTab: Hashable, Sendable { case overview }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                nav
                header
                tabs.coreRise(shown, 0)
                cards
            }
            .padding(Space.s6)
        }
        .scrollIndicators(.automatic)
        .onAppear { shown = true }
    }

    // MARK: Top

    private var nav: some View {
        HStack(spacing: Space.s1) {
            Button("Hosts", systemImage: "chevron.left") { model.back() }
                .buttonStyle(CoreButtonStyle(.plain))
                .help("Back to all hosts" + HostKey.back.help)
            if !host.group.isEmpty {
                Text("/ \(host.group)").coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.tertiary)
            }
        }
    }

    private var header: some View {
        let state = HostWords.reach(host.reach)
        let identity = HStack(alignment: .top, spacing: Space.s5) {
            IconTile(HostWords.symbol(os: host.os), hue: .slate, size: HostsLayout.pageIcon)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(host.name).coreFont(
                    size: width == .narrow ? MacTextSize.large : MacTextSize.pageTitle, weight: .semibold
                )
                .lineLimit(1).help(host.name).accessibilityAddTraits(.isHeader)
                HStack(spacing: Space.s3) {
                    Text(HostWords.fullTarget(host.fields)).coreFont(size: MacTextSize.detail, design: .monospaced)
                        .foregroundStyle(GlassInk.secondary).textSelection(.enabled)
                    StateBadge(state.word, tone: state.tone)
                }
                CoreFlow(spacing: Space.s1h) { chips }.padding(.top, Space.s2)
            }
        }
        return Group {
            if width == .narrow {
                VStack(alignment: .leading, spacing: Space.s3) {
                    identity
                    connect
                }
            } else {
                HStack(alignment: .center, spacing: Space.s5) {
                    identity
                    Spacer(minLength: Space.s2)
                    connect
                }
            }
        }
        .padding(width == .narrow ? Space.s4 : Space.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(MorphIsland(id: host.id, morph: morph))
    }

    @ViewBuilder private var chips: some View {
        ForEach(host.fields.projects, id: \.self) { id in
            CoreChip(model.projectName(id), symbol: Route.projects.symbol).help(
                "In the project \(model.projectName(id))")
        }
        if !host.group.isEmpty { CoreChip(host.group, symbol: "folder").help("Group") }
        if let jump = model.jumpHost(of: host) { CoreChip("via \(jump.name)", symbol: "arrow.turn.up.right") }
    }

    /// Connect, the machine it runs from, and •••. At 640 Connect spans the width.
    private var connect: some View {
        HStack(spacing: Space.s2) {
            Button("Connect", systemImage: Route.terminals.symbol) { model.connect(host.id) }
                .buttonStyle(CoreButtonStyle(.prominent, size: .large, busy: model.connecting.contains(host.id)))
                .environment(\.coreKeycap, HostKey.connect.keys)
                .frame(maxWidth: width == .narrow ? .infinity : nil)
                .help("Open an SSH terminal to \(host.name)" + HostKey.connect.help)
            CoreSelect(
                nil,
                selection: Binding(get: { model.connectMachine?.id ?? "" }, set: { model.useMachine($0) }),
                options: model.machines.filter(\.online).map {
                    CoreSelectOption($0.id, "from \($0.name)", symbol: $0.symbol)
                },
                accessibilityLabel: "The machine that runs ssh"
            )
            .frame(width: HostsLayout.machinePicker)
            .help("The machine that runs ssh")
            CoreDropdown(items: HostMenus.more(host, model: model)) { CoreIconLabel("ellipsis") }
                .help("Copy SSH Command, Edit, Duplicate, Move to Group, Delete")
                .accessibilityLabel("More")
        }
        .fixedSize(horizontal: width != .narrow, vertical: false)
    }

    private var tabs: some View {
        HStack(spacing: Space.s3) {
            CoreTabs("Host", tabs: [CoreTab(HostTab.overview, "Overview")], selection: $tab)
            Spacer(minLength: Space.s2)
            TimelineView(.everyMinute) { context in
                Text("Last connected \(HostWords.lastConnected(host.lastConnectedAt, now: context.date).lowercased())")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            }
        }
        .padding(.horizontal, Space.s1)
    }

    // MARK: Overview

    private var cards: some View {
        let columns = width == .wide ? 3 : width == .medium ? 2 : 1
        let all: [(String, String, AnyView)] = [
            ("Access", "key", AnyView(access)),
            ("Recent sessions", "clock", AnyView(HostSessions(host: host))),
            ("Notes", "pencil", AnyView(HostNotes(host: host))),
            ("Forwards", "arrow.turn.up.right", AnyView(forwards)),
            ("Projects", Route.projects.symbol, AnyView(projects)),
            ("Actions", "wrench.and.screwdriver", AnyView(actions)),
        ]
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Space.s3, alignment: .top), count: columns),
            alignment: .leading, spacing: Space.s3
        ) {
            ForEach(all.indices, id: \.self) { i in
                card(all[i].0, symbol: all[i].1) { all[i].2 }.coreRise(shown, i + 1)
            }
        }
    }

    /// One card: its heading and what it holds, on the shelf's glass.
    private func card(_ title: String, symbol: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Label(title, systemImage: symbol).coreFont(size: MacTextSize.body, weight: .semibold)
                .labelStyle(.titleAndIcon)
            content()
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreIsland()
    }

    private var access: some View {
        VStack(spacing: 0) {
            InfoRow("Signs in with", HostWords.signsIn(host.fields.auth, keys: model.keys))
            InfoRow("Jump host", model.jumpHost(of: host)?.name ?? "None, connects straight")
            InfoRow("Port", "\(host.fields.port)")
            if !host.fields.options.isEmpty {
                InfoRow("Options", host.fields.options.map { "\($0.name)=\($0.value)" }.joined(separator: ", "))
            }
        }
    }

    private var forwards: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            if host.fields.forwards.isEmpty {
                Text("No port forwards.").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            }
            ForEach(host.fields.forwards, id: \.self) { forward in
                HStack(spacing: Space.s2) {
                    Text("\(forward.localPort)")
                    Image(systemName: "chevron.right").foregroundStyle(GlassInk.tertiary).accessibilityHidden(true)
                    Text("\(forward.remoteHost):\(forward.remotePort)")
                    Spacer(minLength: 0)
                }
                .coreFont(size: MacTextSize.detail, design: .monospaced)
                .padding(.horizontal, Space.s3)
                .frame(minHeight: MacSize.controlMd)
                .background(GlassInk.well, in: coreShape(Radius.control))
            }
            Button("Add Forward…", systemImage: "plus") { model.edit(host.id, advanced: true) }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                .help("Opens Edit Host at Advanced")
                .padding(.top, Space.s1)
        }
    }

    /// The projects it is in, as chips, and Add to Project…, a menu that toggles each one.
    private var projects: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            if host.fields.projects.isEmpty {
                Text("In no project yet.").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            } else {
                CoreFlow(spacing: Space.s1h) {
                    ForEach(host.fields.projects, id: \.self) {
                        CoreChip(model.projectName($0), symbol: Route.projects.symbol)
                    }
                }
            }
            CoreDropdown(
                items: model.stores.projects.records.map { project in
                    CoreDropdownItem(
                        project.name, id: project.id, symbol: Route.projects.symbol,
                        checked: host.fields.projects.contains(project.id)
                    ) { model.toggle(host.id, project: project.id) }
                }
            ) { CoreButtonLabel("Add to Project…", symbol: "plus") }
            .disabled(model.stores.projects.records.isEmpty)
            .help("Add it to a project, or take it out of one")
            .padding(.top, Space.s1)
        }
    }

    private var actions: some View {
        CoreFlow(spacing: Space.s1h) {
            Button("Copy SSH Command", systemImage: "doc.on.doc") { model.copyCommand(host.id) }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            Button("Install Key…", systemImage: "key") { model.keysShown = true }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                .help("Keys: pick one and Install on Host")
            Button("Edit…", systemImage: "pencil") { model.edit(host.id) }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate(host.id) }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            Button("Delete", systemImage: "trash") { model.delete(host.id) }
                .buttonStyle(CoreButtonStyle(.quietDanger, size: .small))
                .help("Delete this host (Undo in the toast)" + HostKey.delete.help)
        }
    }
}

/// Notes about a host: free text, saved as you type. A local view only to hold the text being typed.
private struct HostNotes: View {
    let host: HostItem
    @Environment(HostsModel.self) private var model
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            CoreTextArea(nil, placeholder: "What runs here, who to ask, where the logs are", text: $text)
                .accessibilityLabel("Notes about \(host.name)")
            Text("Saved as you type. Only you see it.").coreFont(size: MacTextSize.meta).foregroundStyle(
                GlassInk.tertiary)
        }
        .onAppear { text = host.fields.notes }
        .onChange(of: text) { _, now in if now != host.fields.notes { model.saveNotes(host.id, now) } }
    }
}

/// Projects as chips that toggle (a host belongs to any number): Add Host's Projects picker. A local view only to keep
/// the sheet short; each chip is the shared `CoreChip`, lit in the accent when picked.
struct ProjectPicker: View {
    let picked: [String]
    let toggle: (String) -> Void
    @Environment(HostsModel.self) private var model

    var body: some View {
        CoreFlow(spacing: Space.s1h) {
            ForEach(model.stores.projects.records) { project in
                let on = picked.contains(project.id)
                Button {
                    toggle(project.id)
                } label: {
                    CoreChip(project.name, symbol: on ? "checkmark" : "plus", tone: on ? .accent : nil)
                }
                .buttonStyle(CoreQuietPressStyle())
                .help(on ? "Take it out of \(project.name)" : "Add it to \(project.name)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
