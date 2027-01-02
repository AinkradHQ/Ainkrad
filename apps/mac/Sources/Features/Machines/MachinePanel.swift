import AinkradKit
import AinkradUI
import SwiftUI

/// The map's details panel (the mockup's `.bpanel`): the machine or app picked on the map. A machine shows its slots,
/// its agents and logins, its system, and Open; an app shows when it was seen, and Revoke… unless it is this Mac.
struct MachinePanel: View {
    let id: String
    @Environment(MachinesModel.self) private var model
    @Environment(UpdatesModel.self) private var updates

    var body: some View {
        // Picking another machine crossfades the content inside the same panel.
        ZStack(alignment: .topLeading) {
            Group {
                if let runner = model.stores.runners[id] {
                    machine(runner)
                } else if let device = model.devices.first(where: { $0.id == id }) {
                    self.device(device)
                }
            }
            .id(id)
            .transition(.opacity)
        }
        .coreAnimation(Motion.out(Motion.ui), value: id)
        .padding(.horizontal, Space.s4).padding(.vertical, Space.s3h)
        .frame(width: MapSize.panel, alignment: .topLeading)
        .coreIsland()
    }

    private func header(_ symbol: String, _ title: String, @ViewBuilder detail: () -> some View) -> some View {
        HStack(spacing: Space.s2h) {
            IconTile(symbol, hue: .slate, size: MacSize.controlLg)
            VStack(alignment: .leading, spacing: Space.half) {
                Text(title).coreFont(size: MacTextSize.title, weight: .semibold).foregroundStyle(GlassInk.primary)
                    .lineLimit(1).accessibilityAddTraits(.isHeader)
                detail()
            }
            Spacer(minLength: Space.s2)
            CoreIconButton(symbol: "xmark", label: "Close (Esc)") { model.selected = nil }
        }
    }

    private func machine(_ runner: Runner) -> some View {
        let slots = model.slots(runner)
        let kind = MachineKind(platform: runner.platform, memoryMb: runner.memoryMb)
        return VStack(alignment: .leading, spacing: Space.s3h) {
            header(kind.symbol, runner.name) { MachineState(runner: runner) }
            VStack(alignment: .leading, spacing: Space.s1h) {
                title("Slots", MachineFacts.busyLine(runner, slots: slots))
                SlotWells(runner: runner, slots: slots)
            }
            MachineUpdateSection(runner: runner)
            VStack(alignment: .leading, spacing: Space.s1) {
                title("Agents and logins", nil)
                if runner.agents.isEmpty { NoAgentsLine(runner: runner) }
                ForEach(model.agents(of: runner), id: \.id) { AgentRow(agent: $0, runner: runner) }
            }
            let system = MachineFacts.system(runner.platform)
            VStack(spacing: 0) {
                InfoRow("System", system.os)
                InfoRow("Architecture", system.arch.isEmpty ? "Unknown" : system.arch)
                if let memory = MachineFacts.memory(runner) { InfoRow("Memory", memory) }
                InfoRow("Runner", updates.versionLine(runner))
                InfoRow("Last seen", runner.online ? "Now" : runner.lastSeenAt.map { MachineFacts.ago($0) } ?? "Never")
                if let joined = model.joined(runner) {
                    InfoRow("Joined", joined.formatted(.dateTime.day().month()))
                }
            }
            HStack {
                Spacer()
                Button {
                    model.open = runner.id
                } label: {
                    Label("Open \(runner.name)", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(CoreButtonStyle(.prominent))
            }
        }
    }

    private func device(_ device: Device) -> some View {
        VStack(alignment: .leading, spacing: Space.s3h) {
            header(DeviceNode.symbol(device), device.name) {
                Text(device.id == model.me ? "This device" : "Signed in to Core").coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.tertiary)
            }
            VStack(spacing: 0) {
                InfoRow("System", MachineFacts.platformLine(device.platform))
                InfoRow("Last seen", DeviceNode.seen(device, me: model.me))
                InfoRow("Paired", device.createdAt.formatted(.dateTime.day().month()))
            }
            HStack {
                Spacer()
                if MachineFacts.canRevoke(device, me: model.me) {
                    Button("Revoke…") { model.revoking = device }.buttonStyle(CoreButtonStyle(.danger))
                } else {
                    Text("Sign out of this Mac in Settings").coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary)
                }
            }
        }
    }

    private func title(_ text: String, _ detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
            Spacer(minLength: Space.s2)
            if let detail {
                Text(detail).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary).lineLimit(1)
            }
        }
    }
}

/// One plain well per slot: the session that holds it, or Free. A session's row opens it.
struct SlotWells: View {
    let runner: Runner
    let slots: SlotCount
    @Environment(MachinesModel.self) private var model

    var body: some View {
        VStack(spacing: Space.s1) {
            ForEach(Array(slots.lights.enumerated()), id: \.offset) { _, session in
                let well = HStack(spacing: Space.s1h) {
                    if let session {
                        StatusDot(
                            color: session.state == .asking ? GlassInk.amber : GlassInk.live, size: StatusDot.small)
                        // The state in a word too, never by colour alone.
                        Text(session.phaseLabel).fontWeight(.semibold)
                            .foregroundStyle(session.state == .asking ? GlassInk.amberInk : GlassInk.live)
                        Text(session.title).fontWeight(.medium).foregroundStyle(GlassInk.primary).lineLimit(1)
                    } else {
                        Text(runner.online ? "Free" : "Offline").foregroundStyle(GlassInk.tertiary)
                    }
                    Spacer(minLength: 0)
                }
                .coreFont(size: MacTextSize.detail)
                .padding(.horizontal, Space.s2h)
                .frame(minHeight: Space.s8 + Space.s1)
                .background(GlassInk.well, in: coreShape(Radius.control))
                if let session { opens(session) { well } } else { well }
            }
            // The newest few: the machine's page lists them all, and a long list would push the panel off the window.
            ForEach(slots.ready.prefix(MapSize.panelReady), id: \.id) { session in
                opens(session) {
                    HStack(spacing: Space.s1h) {
                        StatusDot(color: GlassInk.tertiary, size: StatusDot.small)
                        Text("\(session.phaseLabel): \(session.title)").lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                    .contentShape(Rectangle())
                }
                .padding(.top, Space.s1)
            }
            if slots.ready.count > MapSize.panelReady {
                Text("+\(slots.ready.count - MapSize.panelReady) more on its page")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, Space.s1)
            }
        }
    }

    /// A session's row is a button: a click on it closed the panel and opened nothing (2027-01-01 walk).
    private func opens(_ session: Session, @ViewBuilder row: () -> some View) -> some View {
        Button {
            model.openSession(session.id)
        } label: {
            row()
        }
        .buttonStyle(CoreQuietPressStyle())
        .help("Open it: \(session.title)")
    }
}

/// An agent on a machine: ready and which of Core's accounts it uses, or why it can't start, with Add Account… when
/// Core has none for it, or Install when the machine is missing it.
struct AgentRow: View {
    let agent: Components.Schemas.AgentInfo
    let runner: Runner
    /// Where the row is: on a machine's page its line leads with "Ready" or "Was ready" (offline); the map's panel
    /// leaves that out.
    enum Place {
        case panel
        case page(online: Bool)
    }
    var place = Place.panel
    @Environment(MachinesModel.self) private var model
    @Environment(SettingsModel.self) private var settings

    /// Add Account… opens Settings on Logins with the agent's login sheet: one login flow for the whole app.
    private func addAccount() {
        settings.showLogin(LoginAgent.named(agent.id))
    }

    var body: some View {
        HStack(spacing: Space.s2h) {
            // Each agent's own mark, as Settings › Logins shows it: one orange sparkle for all read as one warning.
            CoreMarkTile(agent.id, size: MacSize.controlMd, lit: settled)
            VStack(alignment: .leading, spacing: 0) {
                Text(agent.name).coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                Text(line).coreFont(size: MacTextSize.detail)
                    .foregroundStyle(settled || agent.missing || agent.checking ? GlassInk.tertiary : GlassInk.amberInk)
                    .lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            if installing {
                Button("Installing…") {}.buttonStyle(CoreButtonStyle(.secondary, size: .small)).disabled(true)
            } else if agent.installable == true {
                // After a failed install the same button runs it again, and says so.
                Button(agent.notInstalled ? "Install" : "Try Again") { Task { await model.install(agent, on: runner) } }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .disabled(!runner.online)
                    .help("Install \(agent.name) on \(runner.name), in its own folder")
            } else if model.needsAccount(agent) {
                Button("Add Account…") { addAccount() }.buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .help("Add a \(agent.name) account to Core: every machine's sessions use it")
            }
        }
        .padding(.vertical, Space.s1)
    }

    private var installing: Bool { agent.installing == true }
    /// Ready, or on its way there: nothing for the person to fix.
    private var settled: Bool { agent.ready || installing }

    private var line: String {
        if installing { return "Installing on \(runner.name)…" }
        guard agent.ready, case .page(let online) = place else { return model.loginLine(agent) }
        return "\(online ? "Ready" : "Was ready") · \(model.loginLine(agent))"
    }
}
