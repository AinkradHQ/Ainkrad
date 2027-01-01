import AinkradKit
import AinkradUI
import SwiftUI

/// Machines: how many AI Sessions each machine runs at once, its alerts, this Mac (with the first release), and
/// Machines' first view (the mockup's `machinesHTML`).
struct MachinesSettings: View {
    @Environment(SettingsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @AppStorage(Prefs.machinesView) private var layout: MachinesView

    var body: some View {
        VStack(spacing: Space.s4) {
            slots
            alerts
            GlassSection(
                "This Mac works too", sub: "Run AI Sessions on this Mac as well", symbol: "laptopcomputer",
                hue: .accent, index: 2
            ) {
                thisMac
            }
            GlassSection(
                "Open Machines as", sub: "The first view of Machines", symbol: "macwindow", hue: .accent, index: 3
            ) {
                CorePreviewSplit {
                    CoreSettingLine("View") {
                        CoreSegmented(
                            "Open Machines as",
                            segments: [CoreSegment(MachinesView.map, "Map"), CoreSegment(.list, "List")],
                            selection: $layout, small: true)
                    }
                } preview: {
                    MapListPreview(layout: layout)
                }
            }
        }
    }

    /// This Mac's own machine, when it runs one: the row read "Not available yet" beside a switch that was off, three
    /// rows under this Mac running a session (2027-01-01 walk).
    @ViewBuilder private var thisMac: some View {
        if let mine = model.stores.runners.records.first(where: { $0.id == TerminalLocal.machineID }) {
            CoreSettingLine(
                "This Mac is a machine", sub: "It runs AI Sessions as “\(mine.name)”. Its slots are above."
            ) {
                CoreStatusLine(
                    mine.online ? "Online" : "Offline", color: mine.online ? GlassInk.green : GlassInk.tertiary)
            }
        } else {
            CoreSettingLine(
                "This Mac isn’t a machine yet",
                sub: "Add Machine in Machines gives you one line: run it in a terminal on this Mac."
            ) {
                Button("Open Machines") { shell.go(.machines) }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .help("Open Machines, where Add Machine is")
            }
        }
    }

    private var slots: some View {
        GlassSection(
            "Slots", sub: "How many AI Sessions each machine runs at once", symbol: Route.machines.symbol, hue: .accent,
            index: 0
        ) {
            VStack(spacing: 0) {
                let runners = model.stores.runners.records
                if runners.isEmpty {
                    Text(
                        verbatim: model.stores.runners.loaded
                            ? "No machines yet. Add one in Machines." : "Loading machines…"
                    ).coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(runners) { runner in SlotsRow(runner: runner) }
            }
        }
    }

    private var alerts: some View {
        GlassSection("Alerts", sub: "When Ainkrad tells you about a machine", symbol: "bell", hue: .accent, index: 1) {
            AlertSwitches(kinds: [.machineOffline, .agentLoggedOut])
        }
    }
}

/// One machine: its state, its slots as lights (busy ones green) and a stepper that sets how many it runs.
private struct SlotsRow: View {
    let runner: Runner
    @Environment(SettingsModel.self) private var model
    @Environment(MachinesModel.self) private var machines
    /// The count asked for, until the machine says hello with it.
    @State private var asked: Int?
    /// Why the last change didn't take (offline, couldn't save), under the row.
    @State private var problem: String?
    @State private var setting: Task<Void, Never>?

    private var busy: Int {
        model.stores.sessions.records.filter { $0.runnerId == runner.id && $0.state.isBusy }.count
    }

    var body: some View {
        let total = asked ?? runner.slots ?? 1
        VStack(alignment: .leading, spacing: 0) {
            CoreSettingLine(runner.name, symbol: runner.platform.hasPrefix("macos") ? "laptopcomputer" : "server.rack")
            {
                CoreStatusLine(
                    [runner.online ? (busy > 0 ? "Online · \(busy) working" : "Online") : "Offline", carries]
                        .compactMap { $0 }.joined(separator: " · "),
                    color: runner.online ? GlassInk.green : GlassInk.tertiary)
            } trailing: {
                HStack(spacing: Space.s2) {
                    SlotMeter(total: total, busy: busy)
                    CoreNumberStepper(
                        value: Binding(get: { total }, set: { set($0) }), in: Prefs.slotRange,
                        noun: "AI Sessions at once on \(runner.name)")
                }
            }
            if let problem = problem ?? MachineFacts.shortOfMemory(runner) ?? tooMany(total) {
                Text(verbatim: problem).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.amberInk)
                    .padding(.leading, Space.s8 + Space.s3)
                    .padding(.bottom, Space.s2)
                    .transition(.opacity)
            }
        }
        .animation(Motion.out(Motion.hover), value: problem ?? MachineFacts.shortOfMemory(runner) ?? tooMany(total))
        // The machine took the new count: what it says is the truth again.
        .onChange(of: runner.slots) { asked = nil }
    }

    /// "16 GB, about 4 at once": a slot count was a bare number, with nothing about what the machine can carry.
    private var carries: String? {
        guard let memory = MachineFacts.memory(runner), let count = MachineFacts.comfortable(runner) else { return nil }
        return "\(memory), about \(count) at once"
    }

    /// More slots than the machine's memory carries: said under the row, in amber.
    private func tooMany(_ total: Int) -> String? {
        guard let memory = MachineFacts.memory(runner), let count = MachineFacts.comfortable(runner), total > count
        else { return nil }
        return "\(memory) of memory carries about \(count) at once. More may slow \(runner.name) down."
    }

    /// Steps quickly in a row send only the last count, a moment after the last step.
    private func set(_ count: Int) {
        asked = count
        problem = nil
        setting?.cancel()
        setting = Task {
            try? await Task.sleep(for: Prefs.slotsSettle)
            guard !Task.isCancelled else { return }
            if let why = await machines.setSlots(runner, to: count) {
                asked = nil
                problem = why
            }
        }
    }
}

/// A machine's slots as small squares: lit up to the count, green while busy.
struct SlotMeter: View {
    let total: Int
    let busy: Int
    @Environment(\.accessibilityReduceMotion) private var reduce

    static let shown = 8

    var body: some View {
        HStack(spacing: Space.half + 1) {
            ForEach(0..<max(Self.shown, min(total, Prefs.slotRange.upperBound)), id: \.self) { i in
                coreShape(Space.half + 1)
                    .fill(i < busy ? GlassInk.green : GlassInk.track)
                    .frame(width: Space.s2h, height: Space.s2h)
                    .opacity(i < total ? 1 : 0)
                    .scaleEffect(i < total || reduce ? 1 : 0.6)
            }
        }
        .animation(Motion.out(Motion.hover), value: total)
        .animation(Motion.out(Motion.hover), value: busy)
        .help("\(busy) busy, \(max(0, total - busy)) free")
        .accessibilityHidden(true)
    }
}

/// Map or list: a small map (Core and three machines) or three list rows, crossfading.
struct MapListPreview: View {
    let layout: MachinesView
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        ZStack {
            map.opacity(layout == .map ? 1 : 0).scaleEffect(layout == .map || reduce ? 1 : 0.96)
            list.opacity(layout == .list ? 1 : 0).scaleEffect(layout == .list || reduce ? 1 : 0.96)
        }
        .frame(height: Space.s8 * 2 - Space.s2)
        .animation(Motion.out(Motion.hover), value: layout)
    }

    private var map: some View {
        HStack(spacing: 0) {
            coreShape(Space.s1).fill(GlassInk.secondary).frame(width: Space.s5, height: Space.s3h)
            ZStack {
                ForEach([-17.0, 0, 17], id: \.self) { angle in
                    coreShape(1).fill(GlassInk.tertiary.opacity(0.6)).frame(width: Space.s8 * 2, height: 2)
                        .rotationEffect(.degrees(angle), anchor: .leading)
                }
            }
            .frame(width: Space.s8 * 2)
            VStack(spacing: Space.s2) {
                ForEach(0..<3, id: \.self) { _ in
                    coreShape(Space.half + 1).fill(GlassInk.tertiary).frame(width: Space.s4 + 2, height: Space.s3)
                }
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: Space.s1h) {
            ForEach([Space.s8 * 4 + Space.s4, Space.s8 * 3 + Space.s5, Space.s8 * 3], id: \.self) { width in
                coreShape(Space.half + 1).fill(GlassInk.tertiary.opacity(0.6)).frame(width: width, height: Space.s2h)
            }
        }
    }
}
