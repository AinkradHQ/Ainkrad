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
        // One animation for both islands, so the screen follows the sidebar's edge instead of jumping or lagging.
        .coreAnimation(Motion.out(Motion.move), value: rail)
        .padding(Space.s4)
        .frame(minWidth: 1100, idealWidth: 1440, minHeight: 640, idealHeight: 900)
        .ignoresSafeArea()
        .background { DesktopWallpaper() }
        .overlay {
            // A click anywhere outside the glance closes it.
            if shell.glanceOpen || shell.coreMenuOpen {
                Color.clear.contentShape(Rectangle()).onTapGesture {
                    shell.glanceOpen = false
                    shell.coreMenuOpen = false
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if shell.glanceOpen {
                // Just under the title row, its right edge on the island's (mockup: `right: 16px; top: 100px`).
                BellGlance().padding(.top, Space.s4 + 58).padding(.trailing, Space.s4)
                    .coreModalEntrance()
            }
            if shell.coreMenuOpen {
                CoreGlance().padding(.top, Space.s4 + 58).padding(.trailing, Space.s4)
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
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        VStack(spacing: 0) {
            TitleRow()
            // Changing screens: the old one fades out while the new one fades in and rises 8 pt (Reduce Motion: fade).
            ZStack(alignment: .topLeading) {
                screen
                    .id(shell.route)
                    .transition(
                        .asymmetric(
                            insertion: .opacity.combined(with: .offset(y: coreMove(reduce, 8))),
                            removal: .opacity))
            }
            .padding(.horizontal, Space.s6)
            .padding(.bottom, Space.s6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .coreAnimation(Motion.out(Motion.ui), value: shell.route)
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

/// Title and subtitle, then the live status. New AI Session (⌘N) and Go to or do (⌘K) have no buttons here: their
/// shortcuts open them from anywhere.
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
            StatusCluster().fixedSize()
        }
        .padding(.leading, Space.s6)
        .padding(.trailing, Space.s4)
        .frame(height: 60)
        .coreAnimation(Motion.out(Motion.ui), value: shell.route)
    }
}

/// Machines online, AI Sessions running, the amber bell that opens the "Needs you" glance, and the Core link. Each
/// count hides while it is unknown.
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
            CoreLinkChip()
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

/// The Core link beside the bell: a Core icon with a small square in the state's colour. It opens the Core glance.
private struct CoreLinkChip: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        Button {
            shell.coreMenuOpen.toggle()
        } label: {
            Image(systemName: "server.rack").coreFont(size: MacTextSize.body)
                .foregroundStyle(GlassInk.secondary)
                .overlay(alignment: .bottomTrailing) {
                    coreShape(2).fill(shell.link.color).frame(width: 7, height: 7).offset(x: 3, y: 2)
                        .coreAnimation(Motion.out(Motion.ui), value: shell.link)
                }
                .frame(width: MacSize.controlMd, height: MacSize.controlMd)
        }
        .buttonStyle(ShellButtonStyle(selected: shell.coreMenuOpen))
        .help("Home Core: \(shell.link.label)")
        .accessibilityLabel("Home Core, \(shell.link.label)")
    }
}

/// The Core glance: its state, address and version, and the way to its settings. Esc or a click outside closes it.
struct CoreGlance: View {
    @Environment(ShellModel.self) private var shell
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Home Core").coreFont(size: MacTextSize.headline, weight: .semibold)
                .padding(.horizontal, Space.s2).padding(.top, 6).padding(.bottom, Space.s2)
                .accessibilityAddTraits(.isHeader)
            row("Status") {
                HStack(spacing: 6) {
                    coreShape(2).fill(shell.link.color).frame(width: Space.s2, height: Space.s2)
                    Text(shell.link.label)
                }
            }
            if let address = shell.coreAddress { row("Address") { Text(address).textSelection(.enabled) } }
            if let version = shell.coreVersion { row("Version") { Text(version) } }
            Button {
                shell.coreMenuOpen = false
                openWindow(id: SettingsView.windowID)
            } label: {
                Label("Core settings…", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(CoreButtonStyle(.secondary))
            .padding(.horizontal, Space.s2).padding(.top, Space.s2).padding(.bottom, 6)
        }
        .frame(width: 280, alignment: .leading)
        .corePanel(radius: Radius.cardMac, padding: Space.s2)
        .coreEscape {
            shell.coreMenuOpen = false
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Home Core")
    }

    private func row(_ name: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: Space.s3) {
            Text(name).foregroundStyle(ShellInk.tertiary)
            Spacer(minLength: Space.s2)
            value().foregroundStyle(GlassInk.secondary).lineLimit(1)
        }
        .coreFont(size: MacTextSize.body)
        .padding(.horizontal, Space.s2)
        .frame(height: 32)
    }
}

extension CoreLink {
    /// The state's colour: green, amber, red, or quiet grey when not connected.
    var color: Color {
        switch self {
        case .connected: GlassInk.green
        case .reconnecting: GlassInk.amber
        case .updateCore: GlassInk.red
        case .notConnected: ShellInk.tertiary
        }
    }
}
