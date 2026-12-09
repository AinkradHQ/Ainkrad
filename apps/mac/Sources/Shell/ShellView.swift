import AinkradUI
import SwiftUI

/// The whole window: the desktop wallpaper with two glass islands on it (the sidebar and the screen), 16 pt from the
/// edges and 12 pt apart, sharing one top and bottom. The bell's glance and the launcher float above.
struct ShellView: View {
    @Environment(ShellModel.self) private var shell
    @AppStorage("shell.rail") private var rail = false

    var body: some View {
        @Bindable var shell = shell
        HStack(spacing: Space.s3) {
            Sidebar(rail: $rail)
            ScreenIsland()
        }
        .padding(Space.s4)
        .frame(minWidth: 1100, idealWidth: 1440, minHeight: 640, idealHeight: 900)
        .ignoresSafeArea()
        .background { DesktopWallpaper() }
        .overlay {
            // A click anywhere outside the glance closes it.
            if shell.glanceOpen {
                Color.clear.contentShape(Rectangle()).onTapGesture { shell.glanceOpen = false }
            }
        }
        .overlay(alignment: .topTrailing) {
            if shell.glanceOpen {
                // Just under the title row, its right edge on the island's (mockup: `right: 16px; top: 100px`).
                BellGlance().padding(.top, Space.s4 + 58).padding(.trailing, Space.s4)
                    .coreModalEntrance()
            }
        }
        .overlay {
            if shell.launcherOpen { LauncherOverlay() }
        }
        .coreToast($shell.toast)
        .onChange(of: rail) { MainWindow.railChanged(rail) }
    }
}

/// The screen island: the title row, then the screen.
private struct ScreenIsland: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        VStack(spacing: 0) {
            TitleRow()
            screen
                .padding(.horizontal, Space.s6)
                .padding(.bottom, Space.s6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coreFrame(radius: Radius.pane)
    }

    @ViewBuilder private var screen: some View {
        switch shell.route {
        case .home: HomeScreen()
        case .sessions: SessionsScreen()
        case .projects: ProjectsScreen()
        case .machines: MachinesScreen()
        }
    }
}

/// Title and subtitle, then "Go to or do… ⌘K", the live status and the primary "New AI Session ⌘N".
private struct TitleRow: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        HStack(spacing: Space.s2) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                Text(shell.route.title).coreFont(size: MacTextSize.large, weight: .semibold).tracking(-0.2)
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize()
                Text(shell.subtitle(for: shell.route)).foregroundStyle(ShellInk.tertiary)
            }
            .lineLimit(1)
            Spacer(minLength: Space.s3)
            Button {
                shell.launcherOpen = true
            } label: {
                HStack(spacing: Space.s2) {
                    Image(systemName: "magnifyingglass").coreFont(size: MacTextSize.body)
                    Text("Go to or do…")
                    Spacer(minLength: Space.s2)
                    KeyHint("⌘K")
                }
                .foregroundStyle(ShellInk.tertiary)
                .padding(.horizontal, 10)
                .frame(width: 240, height: MacSize.controlMd)
            }
            .buttonStyle(ShellButtonStyle(restFill: GlassInk.well))
            .help("Go to a screen or run a command (⌘K)")
            .fixedSize()
            StatusCluster().fixedSize()
            Button {
                shell.perform(.newSession)
            } label: {
                Label("New AI Session", systemImage: "plus")
            }
            .buttonStyle(CoreButtonStyle(.prominent))
            .environment(\.coreKeycap, "⌘N")
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.leading, Space.s6)
        .padding(.trailing, Space.s4)
        .frame(height: 60)
    }
}

/// Machines online, AI Sessions running and the amber bell that opens the "Needs you" glance. Each hides while its
/// count is unknown.
private struct StatusCluster: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        HStack(spacing: 2) {
            if let online = shell.machinesOnline, let total = shell.machinesTotal {
                chip(Route.machines.symbol, "\(online) of \(total)", help: "Machines online") {
                    shell.go(.machines)
                }
            }
            if let running = shell.running?.count {
                chip(Route.sessions.symbol, "\(running)", help: "Running AI Sessions") { shell.go(.sessions) }
            }
            if let asks = shell.asks?.count {
                chip("bell", "\(asks)", help: "Needs you", amber: asks > 0) { shell.glanceOpen.toggle() }
            }
        }
    }

    private func chip(
        _ symbol: String, _ text: String, help: String, amber: Bool = false, run: @escaping () -> Void
    ) -> some View {
        Button(action: run) {
            HStack(spacing: 6) {
                Image(systemName: symbol).coreFont(size: MacTextSize.body)
                Text(text).monospacedDigit().contentTransition(.numericText())
            }
            .coreFont(size: 12, weight: .medium)
            .foregroundStyle(amber ? GlassInk.amberInk : GlassInk.secondary)
            .padding(.horizontal, Space.s2)
            .frame(height: MacSize.controlMd)
        }
        .buttonStyle(ShellButtonStyle(selected: amber && shell.glanceOpen))
        .help(help)
        .accessibilityLabel("\(help): \(text)")
    }
}
