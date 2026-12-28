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

/// The Core: its state, address and version; with an update around, one line about it and its one action.
struct CoreGlance: View {
    @Environment(ShellModel.self) private var shell
    @Environment(UpdatesModel.self) private var updates

    var body: some View {
        GlancePanel(title: shell.coreName.map { "\($0) Core" } ?? "Core", width: 300) {
            GlanceRow("Status") {
                HStack(spacing: 6) {
                    StatusDot(color: shell.link.color)
                    Text(shell.link.label)
                }
            }
            if let address = shell.coreAddress { GlanceRow("Address") { Text(address).textSelection(.enabled) } }
            if let version = shell.coreVersion { GlanceRow("Version") { Text(version) } }
            if let update = UpdateGlance(updates) {
                UpdateBlock(update: update)
                GlanceButton("Open Updates", symbol: "arrow.down.circle") {
                    shell.openMenu = nil
                    shell.settings.open(.general, tab: .updates)
                    if !shell.settingsOpen { shell.go(.settings) }
                }
            }
        }
    }
}

/// What the top bar says about the model's headline: nil when there is nothing to do.
struct UpdateGlance {
    let headline: UpdatesModel.Headline
    let mark: Color
    let label: String
    let title: String
    let line: String

    @MainActor init?(_ updates: UpdatesModel) {
        headline = updates.headline
        let target = updates.target ?? ""
        (title, line) = updates.words(headline)
        switch headline {
        case .running: (mark, label) = (GlassInk.amber, "updating to \(target)")
        case .failed: (mark, label) = (GlassInk.red, "the update didn't finish")
        case .ready: (mark, label) = (GlassInk.primary, "\(target) is ready")
        case .restart: (mark, label) = (GlassInk.primary, "restart to finish the update")
        case .waiting: (mark, label) = (GlassInk.amber, title)
        case .checkFailed, .current: return nil
        }
    }
}

/// The update's line and its one action, in a well under the Core's rows.
private struct UpdateBlock: View {
    let update: UpdateGlance
    @Environment(UpdatesModel.self) private var updates

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(update.title).coreFont(size: MacTextSize.body, weight: .semibold)
            Text(update.line).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary).lineLimit(2)
            actions
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GlassInk.well, in: coreShape(Radius.control))
        .padding(.top, Space.s2)
    }

    /// Waiting isn't work under way: no bar, and Update Now… is a step away in Updates.
    @ViewBuilder private var actions: some View {
        switch update.headline {
        case .ready(let parts):
            row {
                if updates.release != nil {
                    Button("What's New") { updates.showingNews = true }.buttonStyle(CoreButtonStyle(.plain))
                }
                Button(parts.count > 1 ? "Update All" : "Update") { Task { await updates.updateAll() } }
                    .buttonStyle(CoreButtonStyle(.prominent))
            }
        case .failed(let part):
            row {
                Button("Try Again") { Task { await updates.retry(part) } }.buttonStyle(CoreButtonStyle(.prominent))
            }
        case .restart:
            row { Button("Restart Ainkrad") { updates.app.restart() }.buttonStyle(CoreButtonStyle(.prominent)) }
        case .running:
            CoreBusyBar().frame(maxWidth: .infinity).padding(.top, Space.s2)
        case .waiting, .checkFailed, .current:
            EmptyView()
        }
    }

    private func row(@ViewBuilder _ buttons: () -> some View) -> some View {
        HStack(spacing: Space.s2) {
            Spacer(minLength: 0)
            buttons()
        }
        .padding(.top, Space.s2)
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
