import AinkradKit
import AinkradUI
import SwiftUI

/// One light per slot: working is live blue and breathes, asking is amber, free is dim; offline dims all. Hover says
/// which session holds it.
struct SlotLights: View {
    let runner: Runner
    let slots: SlotCount
    /// Machines is in front and seen (`coreLoopsPaused`): lights breathe only then, like the pulses.
    @Environment(\.coreLoopsPaused) private var paused
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        // A working slot breathes, each light `lightStagger` behind the one before it (the mockup's `.led.w`), on
        // Core Animation (`BreathingDot`): drawn from the clock it re-rendered the whole window 15 times a second. Still
        // under Reduce Motion and while Machines is behind.
        HStack(spacing: Space.s1) {
            ForEach(Array(slots.lights.enumerated()), id: \.offset) { i, session in
                let working = !paused && !reduce && (session?.state.isRunning ?? false)
                BreathingDot(
                    color: color(session), radius: MapSize.lightRadius, period: working ? MapMotion.breath : 0,
                    low: MapInk.breathLow, behind: MapMotion.lightStagger * Double(i)
                )
                .frame(width: MapSize.light.width, height: MapSize.light.height)
                .opacity(runner.online ? 1 : 0.5)
                // The hover words on a clear square: the dot's own view leaves the pointer to SwiftUI.
                .overlay { Color.clear.contentShape(Rectangle()).help(help(session)) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MachineFacts.busyLine(runner, slots: slots))
    }
    private func color(_ session: Session?) -> Color {
        guard runner.online, let session else { return GlassInk.track }
        return session.state == .asking ? GlassInk.amber : GlassInk.live
    }

    private func help(_ session: Session?) -> String {
        guard runner.online else {
            return runner.lastSeenAt.map { "Offline since \(MachineFacts.ago($0))" } ?? "Offline"
        }
        guard let session else { return "Free slot: a new AI Session starts at once" }
        return "\(MachineFacts.stateWord(session.state)): \(session.title)"
    }
}

/// "▪ Online" or "▪ Offline · last seen 2 h ago".
struct MachineState: View {
    let runner: Runner

    var body: some View {
        HStack(spacing: Space.s1h) {
            StatusDot(color: runner.online ? GlassInk.green : GlassInk.tertiary, size: StatusDot.small)
            Text(MachineFacts.stateWord(runner)).lineLimit(1)
        }
        .coreFont(size: MacTextSize.detail, weight: .medium)
        .foregroundStyle(runner.online ? GlassInk.primary : GlassInk.secondary)
    }
}

/// An agent on a machine as a chip: ready with a check, or what keeps it from starting.
struct AgentChip: View {
    let agent: Components.Schemas.AgentInfo

    var body: some View {
        // Not installed is an offer (the page's Install), and checking is pending: quiet chips without the triangle.
        CoreChip(
            agent.ready
                ? agent.name
                : agent.missing
                    ? "\(agent.name) · not installed"
                    : "\(agent.name) · \(MachineFacts.shortReason(agent).lowercased())",
            symbol: agent.ready
                ? "checkmark"
                : agent.missing ? "arrow.down.square" : agent.checking ? "clock" : "exclamationmark.triangle"
        )
        .help(
            agent.ready
                ? "\(agent.name) is ready"
                : agent.checking
                    ? "The machine is checking \(agent.name)"
                    : "\(agent.name) can't start: \(MachineFacts.reason(agent))")
    }
}

/// A machine's agents as chips in the node's width: all that fit, then "+N" for the rest. Agents that can't start come
/// first, so a problem is never the one hidden.
struct AgentChips: View {
    let agents: [Components.Schemas.AgentInfo]

    var body: some View {
        let ordered = agents.filter { !$0.ready } + agents.filter(\.ready)
        // Every chip, wrapping; only when that would take more than two rows, as many as fit and "+N".
        ViewThatFits(in: .vertical) {
            ForEach((0...ordered.count).reversed(), id: \.self) { shown in
                CoreFlow(spacing: Space.s1, lineSpacing: Space.s1) {
                    ForEach(ordered.prefix(shown), id: \.id) { AgentChip(agent: $0) }
                    if shown < ordered.count {
                        CoreChip("+\(ordered.count - shown)")
                            .help(ordered.dropFirst(shown).map(\.name).joined(separator: ", "))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // Offers two rows of room but takes only what the chips use: a `maxHeight` frame would grow to fill it.
        .modifier(CapHeight(max: MacSize.chip * 2 + Space.s1))
    }
}

/// "Needs you  Pick a cache for…" or "Working  Fix coupon rounding…": the first live session, or a calm line.
struct LiveLine: View {
    let runner: Runner
    let slots: SlotCount
    @Environment(MachinesModel.self) private var model

    var body: some View {
        if runner.online {
            line
        } else if let first = slots.ready.first {
            // Offline: what waits for it, as "Waiting  Add a word count…"; nothing when nothing waits.
            HStack(spacing: Space.s2) {
                Text("Waiting").foregroundStyle(GlassInk.tertiary)
                Text(first.title).foregroundStyle(GlassInk.primary).lineLimit(1)
            }
            .coreFont(size: MacTextSize.detail)
        }
    }

    private var line: some View {
        HStack(spacing: Space.s2) {
            if let session = slots.running.first(where: { $0.state == .asking }) ?? slots.running.first {
                Text(MachineFacts.stateWord(session.state)).fontWeight(.semibold)
                    .foregroundStyle(session.state == .asking ? GlassInk.amberInk : GlassInk.live)
                Text(session.title).foregroundStyle(GlassInk.primary).lineLimit(1)
                Spacer(minLength: 0)
                if let project = model.stores.projects[session.projectId] {
                    Text(project.name).foregroundStyle(GlassInk.tertiary).lineLimit(1)
                }
            } else {
                Text(calm).foregroundStyle(GlassInk.tertiary).lineLimit(1)
            }
        }
        .coreFont(size: MacTextSize.detail)
    }

    private var calm: String {
        return slots.free.map { "Nothing running · \(MachineFacts.plural($0, "slot")) free" } ?? "Nothing running"
    }
}

/// A machine on the map: kind, name, state, slot lights, agents and what runs. A click shows it in the panel.
struct MachineNode: View {
    let runner: Runner
    @Environment(MachinesModel.self) private var model
    @Environment(\.machineSpace) private var space

    var body: some View {
        let slots = model.slots(runner)
        let selected = model.selected == runner.id
        Button {
            model.selected = selected ? nil : runner.id
        } label: {
            VStack(alignment: .leading, spacing: Space.s2h) {
                HStack(spacing: Space.s2h) {
                    IconTile(
                        MachineKind(platform: runner.platform, memoryMb: runner.memoryMb).symbol, hue: .slate,
                        size: MacSize.controlLg)
                    VStack(alignment: .leading, spacing: Space.half) {
                        Text(runner.name).coreFont(size: MacTextSize.title, weight: .semibold)
                            .foregroundStyle(GlassInk.primary).lineLimit(1)
                        MachineState(runner: runner)
                    }
                }
                // Offline, everything under the name is last known: greyed (the mockup's `.bnode.off`).
                Group {
                    HStack(spacing: Space.s2h) {
                        SlotLights(runner: runner, slots: slots)
                        Text(MachineFacts.busyLine(runner, slots: slots, short: true)).coreFont(
                            size: MacTextSize.detail
                        )
                        .foregroundStyle(GlassInk.secondary).lineLimit(1)
                    }
                    if !runner.agents.isEmpty { AgentChips(agents: model.agents(of: runner)) }
                    LiveLine(runner: runner, slots: slots)
                    MachineUpdateLine(runner: runner)
                }
                .opacity(runner.online ? 1 : MapInk.offline)
            }
            .padding(Space.s3)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(selected ? GlassInk.selection : .clear, in: coreShape(Radius.pane))
            .coreIsland()
            .machineMatch(runner.id, in: space)
            .contentShape(coreShape(Radius.pane))
            .coreAnimation(Motion.out(Motion.ui), value: selected)
        }
        .buttonStyle(CoreNodePressStyle())
        .help("Show \(runner.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Core in the middle of the map: its address, and how many machines and apps it has.
struct CoreNode: View {
    @Environment(MachinesModel.self) private var model
    @Environment(ShellModel.self) private var shell
    var compact = false
    /// A narrow strip shows Core as its tile alone (the mockup's `.w640`).
    var tileOnly = false

    /// In a page's strip or a sheet's small map it is a plain well inside that glass; on the map, its own island.
    @ViewBuilder var body: some View {
        if compact {
            content.padding(.horizontal, Space.s3).padding(.vertical, Space.s2h)
                .background(GlassInk.well, in: coreShape(Radius.cardMac))
        } else {
            content.padding(.horizontal, Space.s4).frame(maxWidth: .infinity, maxHeight: .infinity).coreIsland()
        }
    }

    private var content: some View {
        HStack(spacing: Space.s2h) {
            IconTile(
                "server.rack", hue: compact ? .slate : .accent, size: compact ? MacSize.controlMd : Space.s8 + Space.s2)
            if !tileOnly { labels }
            if !compact { Spacer(minLength: 0) }
        }
        .help(name)
        .accessibilityElement(children: .combine)
    }

    /// Core's own name (from /health), else its host:port.
    private var name: String { shell.coreName ?? shell.coreAddress ?? "Your Core" }

    private var labels: some View {
        VStack(alignment: .leading, spacing: Space.half) {
            Text(name)
                .coreFont(size: compact ? MacTextSize.body : MacTextSize.title, weight: .semibold)
                .foregroundStyle(GlassInk.primary).lineLimit(1)
            Text(compact ? "Your Core" : detail).coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.secondary).lineLimit(1)
        }
    }

    private var detail: String {
        let machines = model.stores.runners.records.count
        return
            "Your Core · \(MachineFacts.plural(machines, "machine")) · \(MachineFacts.plural(model.apps.count, "device"))"
    }
}

/// The node that adds a machine (⌃⌘M).
struct AddNode: View {
    @Environment(ShellModel.self) private var shell
    var detail = "Run one line on it"

    var body: some View {
        Button {
            shell.run(.addMachine)
        } label: {
            HStack(spacing: Space.s2h) {
                IconTile("plus", hue: .faint, size: MacSize.controlLg)
                VStack(alignment: .leading, spacing: Space.half) {
                    Text("Add Machine…").coreFont(size: MacTextSize.body, weight: .semibold)
                        .foregroundStyle(GlassInk.primary)
                    Text(detail).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(ShellShortcut.addMachine.keys).coreFont(size: MacTextSize.meta, weight: .medium)
                    .foregroundStyle(GlassInk.tertiary)
            }
            .padding(.horizontal, Space.s3h)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coreIsland()
            .opacity(MapInk.addNode)
            .contentShape(coreShape(Radius.pane))
        }
        .buttonStyle(CoreNodePressStyle())
        .help("Add a computer for AI Sessions to run on (\(ShellShortcut.addMachine.keys))")
    }
}

/// An app signed in to Core: its name, when it was last seen, and Revoke… unless it is this Mac.
struct DeviceNode: View {
    let device: Device
    @Environment(MachinesModel.self) private var model

    var body: some View {
        let selected = model.selected == device.id
        // A button, so it takes keyboard focus and VoiceOver reads it as one; Revoke… sits on top of it, outside the
        // label, as a button of its own (a hidden copy in the label keeps its room).
        Button {
            model.selected = selected ? nil : device.id
        } label: {
            HStack(spacing: Space.s2h) {
                IconTile(Self.symbol(device), hue: .slate, size: MacSize.controlMd)
                VStack(alignment: .leading, spacing: 0) {
                    Text(device.name).coreFont(size: MacTextSize.body, weight: .semibold)
                        .foregroundStyle(GlassInk.primary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(Self.seen(device, me: model.me)).coreFont(size: MacTextSize.detail).foregroundStyle(
                        GlassInk.tertiary
                    )
                    .lineLimit(1)
                }
                Spacer(minLength: Space.s2)
                trailing.hidden()
            }
            .padding(.leading, Space.s3).padding(.trailing, Space.s2h)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(selected ? GlassInk.selection : .clear, in: coreShape(Radius.cardMac))
            .coreIsland(radius: Radius.cardMac)
            .contentShape(coreShape(Radius.cardMac))
        }
        .buttonStyle(CoreNodePressStyle(radius: Radius.cardMac))
        .help("Show \(device.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .overlay(alignment: .trailing) { trailing.padding(.trailing, Space.s2h) }
        .coreAnimation(Motion.out(Motion.ui), value: selected)
    }

    @ViewBuilder private var trailing: some View {
        if MachineFacts.canRevoke(device, me: model.me) {
            Button("Revoke…") { model.revoking = device }.buttonStyle(CoreButtonStyle(.quietDanger, size: .small))
                .help("Sign \(device.name) out of Core")
        } else {
            Text("This device").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                .help("Sign this Mac out in Settings, or revoke it from another device")
        }
    }

    static func symbol(_ device: Device) -> String {
        switch MachineFacts.system(device.platform).os {
        case "iOS": "iphone"
        case "macOS": "laptopcomputer"
        default: "terminal"
        }
    }

    /// Not seen for an hour: its line to Core fades (the mockup's `.ln.dev.old`).
    static func old(_ device: Device, now: Date = .now) -> Bool {
        (device.lastSeenAt.map { now.timeIntervalSince($0) > MapMotion.oldDevice }) ?? true
    }

    /// This Mac is talking to Core as you look: "active now", not the age of its last sign-in (2026-12-25 walk).
    static func seen(_ device: Device, me: String? = nil) -> String {
        if device.id == me { return "active now" }
        guard let seen = device.lastSeenAt else { return "not seen yet" }
        let ago = MachineFacts.ago(seen)
        return ago == "now" ? "active now" : "last seen \(ago)"
    }
}

/// Proposes at most `max` points of height to its content and takes the content's own height: room for `ViewThatFits`
/// to choose within, without the empty band a `.frame(maxHeight:)` leaves when it is offered more.
private struct CapHeight: ViewModifier {
    let max: CGFloat

    func body(content: Content) -> some View { Cap(max: max) { content } }

    private struct Cap: Layout {
        let max: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            subviews.first?.sizeThatFits(capped(proposal)) ?? .zero
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: capped(proposal))
        }

        private func capped(_ p: ProposedViewSize) -> ProposedViewSize {
            ProposedViewSize(width: p.width, height: min(p.height ?? max, max))
        }
    }
}

/// When a machine has reported no agents yet (it never said hello, or Core lost them): one plain line, not an empty
/// section.
struct NoAgentsLine: View {
    let runner: Runner

    var body: some View {
        Text("No agents reported yet. They show up when \(runner.name) connects.")
            .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
