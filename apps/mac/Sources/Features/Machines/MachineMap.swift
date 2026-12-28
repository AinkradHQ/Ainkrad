import AinkradKit
import AinkradUI
import SwiftUI

/// Where each node of the map sits for a width (the mockup's `mapLayout`): machines, then Add Machine, take spots
/// in two columns at a fifth and four fifths of the width, two to a row, top-left, top-right, then the next row. Core sits
/// between the upper half of the rows and the lower half, so a line from it reaches every node and no node shares its
/// row. Apps hang off a bus below. Positions are centres: nodes hug their content, and a line ends at the node's edge
/// once its height is known.
struct MapLayout {
    let machines: [CGPoint]
    let add: CGPoint
    let core: CGRect
    let devices: [CGRect]
    /// The row each app is on, and each row's bus.
    let rowOf: [Int]
    let buses: [CGFloat]
    let connectors: [CGFloat]
    let busY: CGFloat
    let height: CGFloat

    /// Room each row of nodes gets: the tallest node (two rows of chips) and a gap.
    static let pitch: CGFloat = 228
    /// The gap above and below Core.
    static let coreGap: CGFloat = Space.s8 + Space.s4
    /// The narrowest an app's node gets before the apps wrap to another row.
    static let deviceMin: CGFloat = 220

    init(width: CGFloat, machines machineCount: Int, devices appCount: Int) {
        let half = MapSize.machine.width / 2
        let left = max(width * 0.2, half)
        let right = min(width * 0.8, width - half)
        let items = machineCount + 1
        let rows = (items + 1) / 2
        let above = (rows + 1) / 2
        let coreY = CGFloat(above) * Self.pitch + Self.coreGap + MapSize.core.height / 2
        let spots = (0..<items).map { i -> CGPoint in
            let row = i / 2
            let y =
                row < above
                ? CGFloat(row) * Self.pitch + Self.pitch / 2
                : coreY + MapSize.core.height / 2 + Self.coreGap + CGFloat(row - above) * Self.pitch + Self.pitch / 2
            return CGPoint(x: i % 2 == 0 ? left : right, y: y)
        }
        machines = Array(spots.prefix(machineCount))
        add = spots[machineCount]
        core = CGRect(
            x: (width - MapSize.core.width) / 2, y: coreY - MapSize.core.height / 2, width: MapSize.core.width,
            height: MapSize.core.height)
        let bottom = (spots.map(\.y).max() ?? 0) + Self.pitch / 2
        busY = max(bottom, core.maxY + Self.coreGap)
        // Apps share one row when they fit at 220 pt or more each (up to the full 320); otherwise even rows, each with
        // its own bus that the trunk from Core reaches.
        let d = MapSize.device
        let gap = Space.s4
        let fit = max(1, Int((width + gap) / (Self.deviceMin + gap)))
        let perRow = max(1, min(appCount, fit))
        let rowCount = appCount == 0 ? 0 : (appCount + perRow - 1) / perRow
        let even = rowCount == 0 ? 0 : (appCount + rowCount - 1) / rowCount
        let w = min(d.width, (width - gap * CGFloat(max(even - 1, 0))) / CGFloat(max(even, 1)))
        let pitch = d.height + Space.s8 + Space.s2
        let top = busY + Space.s8 + Space.s6
        buses = (0..<rowCount).map { top - Space.s4 + CGFloat($0) * pitch }
        devices = (0..<appCount).map { i in
            let (row, col) = (i / even, i % even)
            let inRow = CGFloat(min(even, appCount - row * even))
            let x = width / 2 + (CGFloat(col) - (inRow - 1) / 2) * (w + gap)
            return CGRect(x: x - w / 2, y: top + CGFloat(row) * pitch, width: w, height: d.height)
        }
        rowOf = (0..<appCount).map { $0 / max(even, 1) }
        // Where the line comes down into each row: the trunk under Core for the first; for the next, a gap between
        // the apps above (never through one), so no connector runs behind an app.
        connectors = (0..<rowCount).map { row in
            let above = row == 0 ? 0 : min(even, appCount - (row - 1) * even)
            return row == 0 || above % 2 == 0 ? width / 2 : width / 2 + (w + gap) / 2
        }
        height = (devices.last?.maxY ?? busY) + Space.s4
    }

    /// Where the line from `rect`'s centre toward `target` leaves `rect`.
    static func edge(of rect: CGRect, toward target: CGPoint) -> CGPoint {
        let dx = target.x - rect.midX
        let dy = target.y - rect.midY
        let sx = rect.width / 2 / max(abs(dx), 0.001)
        let sy = rect.height / 2 / max(abs(dy), 0.001)
        let s = min(sx, sy, 1)
        return CGPoint(x: rect.midX + dx * s, y: rect.midY + dy * s)
    }
}

/// The map (the mockup's "B · Network map"): Core in the middle, the machines and Add Machine around it, each with a
/// line to Core that carries pulses while it works, and the apps signed in to Core on a bus below.
struct MachineMap: View {
    let width: CGFloat
    @Environment(MachinesModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// Each node's height as drawn, so its line ends at its edge.
    @State private var heights: [String: CGFloat] = [:]
    /// The map has appeared: its nodes rise in one after another, Core first.
    @State private var shown = false

    var body: some View {
        let runners = model.shown
        let apps = model.apps
        let layout = MapLayout(width: width, machines: runners.count, devices: apps.count)
        let intro = !model.mapIntroDone
        ZStack(alignment: .topLeading) {
            lines(layout, runners: runners)
            CoreNode().coreRise(shown, 0).place(layout.core)
            ForEach(Array(zip(runners, layout.machines).enumerated()), id: \.element.0.id) { i, pair in
                MachineNode(runner: pair.0).coreRise(shown, i + 1)
                    .node(id: pair.0.id, width: MapSize.machine.width, at: pair.1, into: $heights)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            AddNode().frame(height: MapSize.add.height).coreRise(shown, runners.count + 1)
                .node(id: "add", width: MapSize.add.width, at: layout.add, into: $heights)
            if !apps.isEmpty, let first = layout.devices.first {
                // Beside the trunk from Core, never across it (it ran through "Apps signed in to Core").
                DevicesCaption()
                    .offset(
                        x: first.minX < layout.core.midX ? layout.core.midX + Space.s3 : first.minX,
                        y: first.minY - Space.s8 - Space.s2)
            }
            ForEach(Array(zip(apps, layout.devices).enumerated()), id: \.element.0.id) { i, pair in
                DeviceNode(device: pair.0).coreRise(shown, runners.count + 2 + i).place(pair.1)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .frame(width: width, height: layout.height, alignment: .topLeading)
        .environment(\.mapIntro, intro)
        // A machine or app leaving (removed here, or by an event from Core) fades out and the map re-flows.
        .animation(reduce ? nil : Motion.out(Motion.ui), value: runners.map(\.id))
        .animation(reduce ? nil : Motion.out(Motion.ui), value: apps.map(\.id))
        // A machine that left takes its height with it.
        .onChange(of: runners.map(\.id)) { _, ids in
            heights = heights.filter { $0.key == "add" || ids.contains($0.key) }
        }
        .onAppear {
            // Coming back from a machine's page: everything is simply there, no second entrance.
            guard intro else {
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { shown = true }
                return
            }
            shown = true
            model.mapIntroDone = true
        }
    }

    private func rect(_ id: String, at: CGPoint, width: CGFloat, fallback: CGFloat) -> CGRect {
        let h = heights[id] ?? fallback
        return CGRect(x: at.x - width / 2, y: at.y - h / 2, width: width, height: h)
    }

    @ViewBuilder private func lines(_ layout: MapLayout, runners: [Runner]) -> some View {
        let apps = model.apps
        let core = layout.core
        ForEach(Array(zip(runners, layout.machines)), id: \.0.id) { runner, at in
            let busy = model.slots(runner).busy
            let node = rect(runner.id, at: at, width: MapSize.machine.width, fallback: MapSize.machine.height)
            MapLine(
                from: MapLayout.edge(of: core, toward: at), to: MapLayout.edge(of: node, toward: core.center),
                look: MapLine.look(runner, busy: busy), packets: runner.online ? busy : 0, delay: MapMotion.machineLine)
        }
        let add = rect("add", at: layout.add, width: MapSize.add.width, fallback: MapSize.add.height)
        MapLine(
            from: MapLayout.edge(of: core, toward: layout.add), to: MapLayout.edge(of: add, toward: core.center),
            look: .off, delay: MapMotion.machineLine)
        if let first = layout.buses.first {
            MapLine(
                from: CGPoint(x: core.midX, y: core.maxY), to: CGPoint(x: core.midX, y: first), look: .device,
                delay: MapMotion.trunkLine)
            ForEach(Array(layout.buses.enumerated()).dropFirst(), id: \.offset) { row, y in
                MapLine(
                    from: CGPoint(x: layout.connectors[row], y: layout.buses[row - 1]),
                    to: CGPoint(x: layout.connectors[row], y: y), look: .device, delay: MapMotion.busLine)
            }
            // Each app hangs off its row's bus on a rounded elbow; an app not seen for an hour has a fainter line.
            ForEach(Array(zip(apps, layout.devices).enumerated()), id: \.element.0.id) { i, pair in
                let row = layout.rowOf[i]
                ElbowLine(
                    from: CGPoint(x: layout.connectors[row], y: layout.buses[row]),
                    to: CGPoint(x: pair.1.midX, y: pair.1.minY)
                )
                .stroke(
                    MapInk.line(DeviceNode.old(pair.0) ? .oldDevice : .device),
                    style: StrokeStyle(lineWidth: MapSize.deviceLine, lineCap: .round)
                )
                .opacity(shown ? 1 : 0)
                .animation(Motion.calm(Motion.out(Motion.reveal), reduce).delay(MapMotion.appLine), value: shown)
                .allowsHitTesting(false)
            }
        }
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

/// Below `MachinesLayout.wide` (the mockup's narrow B): Core on top, a trunk down the left, every machine, Add Machine
/// and app a branch off it.
struct MachineTree: View {
    @Environment(MachinesModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            CoreNode().frame(height: MapSize.core.height)
            Tree(inset: Space.s8 + Space.s2, trunk: MapSize.treeBranch, tail: Space.s6) {
                ForEach(model.shown, id: \.id) { runner in
                    MachineNode(runner: runner)
                        .mapBranch(MapLine.look(runner, busy: model.slots(runner).busy), length: MapSize.treeBranch)
                }
                AddNode(detail: "Run one line on a Linux computer or a Mac").frame(height: MapSize.add.height)
                    .mapBranch(.off, length: MapSize.treeBranch)
                if !model.apps.isEmpty {
                    DevicesCaption().padding(.top, Space.s2)
                    ForEach(model.apps, id: \.id) { device in
                        DeviceNode(device: device).frame(height: MapSize.device.height)
                            .mapBranch(.device, length: MapSize.treeBranch)
                    }
                }
            }
        }
    }
}

/// "Devices  Apps signed in to Core": the caption over the apps, on the map and in the tree.
struct DevicesCaption: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Text("Devices").coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
            Text("Apps signed in to Core").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
        }
    }
}

extension View {
    /// Puts a node at its frame on the map.
    func place(_ frame: CGRect) -> some View {
        self.frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
    }

    /// Puts a node that hugs its content with its centre at `at`, and keeps its drawn height for the lines.
    func node(id: String, width: CGFloat, at: CGPoint, into heights: Binding<[String: CGFloat]>) -> some View {
        self.frame(width: width)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                heights.wrappedValue[id] = $0
            }
            .alignmentGuide(.leading) { $0[HorizontalAlignment.center] - at.x }
            .alignmentGuide(.top) { $0[VerticalAlignment.center] - at.y }
    }
}
