import AinkradUI
import SwiftUI

/// The dropdowns under the top bar's status icons (the bell's is `BellGlance`). Each is a glass panel; Esc or a click
/// outside closes it.
struct MachinesGlance: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        GlancePanel(title: "Machines", width: 280) {
            if let online = shell.machinesOnline, let total = shell.machinesTotal {
                GlanceRow("Online") { Text("\(online) of \(total)").monospacedDigit() }
            } else {
                EmptyLine("No machines yet.").padding(.horizontal, Space.s2)
            }
            GlanceButton("Open Machines", symbol: Route.machines.symbol) { shell.go(.machines) }
        }
    }
}

struct RunningGlance: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        GlancePanel(title: "Running", width: 320) {
            if let running = shell.running, !running.isEmpty {
                ForEach(running) { item in
                    Button {
                        shell.perform(.openSession(id: item.id))
                    } label: {
                        HStack(spacing: Space.s3) {
                            StatusDot(color: GlassInk.live)
                            ItemLabel(item: item)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Space.s2)
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CoreQuietPressStyle(hoverFill: true))
                    .help("Open \(item.title)")
                }
            } else {
                EmptyLine("No AI Sessions running.").padding(.horizontal, Space.s2)
            }
            GlanceButton("Open AI Sessions", symbol: Route.sessions.symbol) { shell.go(.sessions) }
        }
    }
}

/// The Core: its state, address and version.
struct CoreGlance: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        GlancePanel(title: shell.coreName.map { "\($0) Core" } ?? "Core", width: 280) {
            GlanceRow("Status") {
                HStack(spacing: 6) {
                    StatusDot(color: shell.link.color)
                    Text(shell.link.label)
                }
            }
            if let address = shell.coreAddress { GlanceRow("Address") { Text(address).textSelection(.enabled) } }
            if let version = shell.coreVersion { GlanceRow("Version") { Text(version) } }
        }
    }
}

extension CoreLink {
    /// The state's colour: green, amber, red, or quiet grey when not connected.
    var color: Color {
        switch self {
        case .connected: GlassInk.green
        case .reconnecting: GlassInk.amber
        case .updateCore: GlassInk.red
        case .notConnected: GlassInk.tertiary
        }
    }
}

// MARK: Parts

/// A dropdown's panel: a heading, then its rows.
struct GlancePanel<Content: View>: View {
    let title: String
    let width: CGFloat
    @ViewBuilder let content: Content
    @Environment(ShellModel.self) private var shell

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).coreFont(size: MacTextSize.headline, weight: .semibold)
                .padding(.horizontal, Space.s2).padding(.top, 6).padding(.bottom, Space.s2)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(width: width, alignment: .leading)
        .corePanel(radius: Radius.cardMac, padding: Space.s2)
        .coreEscape {
            shell.openMenu = nil
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

struct GlanceRow<Value: View>: View {
    let name: String
    @ViewBuilder let value: Value
    init(_ name: String, @ViewBuilder value: () -> Value) {
        self.name = name
        self.value = value()
    }

    var body: some View {
        HStack(spacing: Space.s3) {
            Text(name).foregroundStyle(GlassInk.tertiary)
            Spacer(minLength: Space.s2)
            value.foregroundStyle(GlassInk.secondary).lineLimit(1)
        }
        .coreFont(size: MacTextSize.body)
        .padding(.horizontal, Space.s2)
        .frame(height: 32)
    }
}

/// The panel's one way onward, at its foot.
struct GlanceButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            Button(action: action) { Label(title, systemImage: symbol) }
                .buttonStyle(CoreButtonStyle(.secondary))
        }
        .padding(.horizontal, Space.s2).padding(.top, Space.s2).padding(.bottom, 6)
    }
}
