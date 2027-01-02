import AinkradUI
import SwiftUI

/// The quick view (the mockup's `quickView`): a glance at one host beside the shelf (a sheet over its bottom at 640),
/// with its command, how it signs in, its jump host and forwards, when you last connected and its recent sessions, then
/// Connect, Open Page, Copy Command and Edit. Esc closes it; ← → switch the host in place. A local view because it
/// is Hosts' own panel; it is built from the island, IconTile, StateBadge, CoreCommand, InfoRow and the buttons.
struct HostQuickView: View {
    let host: HostItem
    @Environment(HostsModel.self) private var model

    var body: some View {
        let state = HostWords.reach(host.reach)
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                IconTile(HostWords.symbol(os: host.os), hue: .slate, size: HostsLayout.tileIcon)
                VStack(alignment: .leading, spacing: Space.half) {
                    Text(host.name).coreFont(size: MacTextSize.sidebarTitle, weight: .semibold).lineLimit(1)
                        .help(host.name).accessibilityAddTraits(.isHeader)
                    HStack(spacing: Space.s2) {
                        StateBadge(state.word, tone: state.tone)
                        // "Not checked yet" had no way to check (2026-12-25 walk).
                        if host.reach == .unknown, model.connectMachine != nil {
                            Button("Check Now") { model.check(host.id) }
                                .buttonStyle(CoreButtonStyle(.plain, size: .small))
                                .help("Ask a machine whether it reaches this host")
                        }
                    }
                }
                Spacer(minLength: 0)
                CoreIconButton(symbol: "xmark", label: "Close (esc)") { model.closeQuickView() }
            }
            // Copy Command below copies it: no second Copy here.
            CoreCommand(model.command(host), layout: .truncates, copies: false)
            facts
            Text("Recent sessions").coreFont(size: MacTextSize.body, weight: .semibold)
            // Its room is kept from the start, so the list loading in never resizes the panel; a host never connected
            // to has none to load, and keeps no empty band.
            HostSessions(host: host, limit: HostsLayout.quickSessionRows)
                .frame(height: host.lastConnectedAt == nil ? nil : HostsLayout.quickSessions, alignment: .top)
            actions
        }
        .padding(Space.s4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(host.name) quick view")
    }

    private var facts: some View {
        VStack(spacing: 0) {
            InfoRow("Key", HostWords.signsIn(host.fields.auth, keys: model.keys, savedPassword: host.hasPassword))
            InfoRow("Jump host", model.jumpHost(of: host)?.name ?? "None")
            InfoRow(
                "Forwards",
                host.fields.forwards.isEmpty ? "None" : host.fields.forwards.map(\.words).joined(separator: ", "))
            TimelineView(.everyMinute) { context in
                InfoRow("Last connected", HostWords.lastConnected(host.lastConnectedAt, now: context.date))
            }
            InfoRow(
                "Projects",
                host.fields.projects.isEmpty
                    ? "None" : host.fields.projects.map(model.projectName).joined(separator: ", "))
        }
    }

    /// Two equal columns, as the mockup: Connect and Open Page, then Copy Command and Edit.
    private var actions: some View {
        Grid(horizontalSpacing: Space.s1h, verticalSpacing: Space.s1h) {
            GridRow {
                Button {
                    model.connect(host.id)
                } label: {
                    fill(Label("Connect", systemImage: Route.terminals.symbol))
                }
                .buttonStyle(CoreButtonStyle(.prominent, size: .medium, busy: model.connecting.contains(host.id)))
                .environment(\.coreKeycap, HostKey.connect.keys)
                .help("Open an SSH terminal to \(host.name)" + HostKey.connect.help)
                if model.connecting.contains(host.id) {
                    Button {
                        model.cancelConnect(host.id)
                    } label: {
                        fill(Text("Cancel"))
                    }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .medium))
                    .help("Stop connecting to \(host.name)")
                } else {
                    Button {
                        model.openPage(host.id)
                    } label: {
                        fill(Text("Open Page"))
                    }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .medium))
                    .environment(\.coreKeycap, HostKey.openPage.keys)
                    .help("The full host page: access, forwards, projects, notes and more" + HostKey.openPage.help)
                }
            }
            GridRow {
                Button {
                    model.copyCommand(host.id)
                } label: {
                    fill(Text("Copy Command"))
                }
                .buttonStyle(CoreButtonStyle(.secondary, size: .medium))
                .help("Copy the ssh command above")
                Button {
                    model.edit(host.id)
                } label: {
                    fill(Text("Edit…"))
                }
                .buttonStyle(CoreButtonStyle(.secondary, size: .medium))
                .help("Edit this host" + HostKey.edit.help)
            }
        }
    }

    /// A button's words across its whole column, on one line.
    private func fill(_ label: some View) -> some View { label.lineLimit(1).frame(maxWidth: .infinity) }
}

/// A host's recent sessions: a running one on top with Open (it reopens its terminal), then the ended ones as history,
/// each on a quiet well. A local view because the quick view and the page both list them, the same way.
struct HostSessions: View {
    let host: HostItem
    var limit = Int.max
    @Environment(HostsModel.self) private var model

    var body: some View {
        let sessions = Array(model.source.sessions(of: host.id).prefix(limit))
        Group {
            if sessions.isEmpty {
                CoreIslandNote(
                    model.source.sessionsFailed(of: host.id)
                        ? "Unable to load recent sessions." : "Never connected yet.")
            } else {
                list(sessions)
            }
        }
        .task(id: host.id) { await model.source.loadSessions(of: host.id) }
    }

    private func list(_ sessions: [HostSession]) -> some View {
        VStack(spacing: Space.s1) {
            ForEach(sessions) { session in
                if session.running {
                    Button {
                        model.openTerminal(session.id)
                    } label: {
                        row(session)
                    }
                    .buttonStyle(CoreQuietPressStyle())
                    .help("Open its terminal in Terminals")
                } else {
                    row(session).help("Ended. Connect starts a new session.")
                }
            }
        }
    }

    private func row(_ session: HostSession) -> some View {
        HStack(spacing: Space.s2) {
            if session.running {
                StatusDot(color: GlassInk.live)
                Text("Running now").fontWeight(.semibold)
            } else {
                Image(systemName: "clock").foregroundStyle(GlassInk.tertiary).accessibilityHidden(true)
                Text(RelativeAge.clock(session.startedAt)).fontWeight(.semibold)
                if let duration = session.duration { Text(CoreFormat.span(Int(duration))) }
            }
            Spacer(minLength: Space.s2)
            Text("on \(session.machineName)").foregroundStyle(GlassInk.tertiary).lineLimit(1)
            if session.running {
                Label("Open", systemImage: "chevron.right").labelStyle(.titleAndIcon).fontWeight(.semibold)
            }
        }
        .coreFont(size: MacTextSize.detail)
        .padding(.horizontal, Space.s3)
        .frame(minHeight: MacSize.controlMd)
        .background(session.running ? GlassInk.selection : GlassInk.well, in: coreShape(Radius.control))
        .accessibilityElement(children: .combine)
    }
}
