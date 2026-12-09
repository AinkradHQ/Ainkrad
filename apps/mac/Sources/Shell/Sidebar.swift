import AinkradUI
import SwiftUI

/// The sidebar island: the window's traffic lights on top, the four screens, then Settings, and the labels toggle
/// at the bottom. Collapses to a 60 pt icon rail (⌃⌘S).
struct Sidebar: View {
    @Binding var rail: Bool
    /// Full screen hides the traffic lights, so their row goes too.
    @State private var fullScreen = false
    @Environment(\.openWindow) private var openWindow

    static let width: CGFloat = 220
    static let railWidth: CGFloat = 60

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            chrome
            ForEach(Route.allCases, id: \.self) { route in
                NavRow(route: route, rail: rail)
            }
            Spacer(minLength: 0)
            Button {
                openWindow(id: SettingsView.windowID)
            } label: {
                RowLabel(symbol: "slider.horizontal.3", title: "Settings", rail: rail) {
                    if !rail { KeyHint("⌘,") }
                }
                .foregroundStyle(GlassInk.secondary)
            }
            .buttonStyle(ShellButtonStyle())
            .help("Open Settings (⌘,)")
            Button {
                rail.toggle()
            } label: {
                RowLabel(symbol: "sidebar.left", title: rail ? "Show labels" : "Hide labels", rail: rail) {
                    if !rail { KeyHint("⌃⌘S") }
                }
                .foregroundStyle(GlassInk.secondary)
            }
            .buttonStyle(ShellButtonStyle())
            .help(rail ? "Show labels (⌃⌘S)" : "Hide labels (⌃⌘S)")
        }
        .padding(.vertical, Space.s3)
        .padding(.horizontal, Space.s2)
        .frame(width: rail ? Self.railWidth : Self.width)
        .frame(maxHeight: .infinity)
        .coreFrame(radius: Radius.pane)
        .coreAnimation(Motion.out(Motion.move), value: fullScreen)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in
            fullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in
            fullScreen = false
        }
    }

    /// The window's own traffic lights sit in this empty row (`MainWindow` moves them there); the rail and full
    /// screen hide them, and the row with them.
    @ViewBuilder private var chrome: some View {
        if !rail && !fullScreen {
            Color.clear.frame(height: MacSize.controlMd).padding(.bottom, Space.s2)
        }
    }
}

/// One screen in the sidebar: icon, name, its badge; the live line under AI Sessions while sessions run.
private struct NavRow: View {
    let route: Route
    let rail: Bool
    @Environment(ShellModel.self) private var shell

    var body: some View {
        let on = shell.route == route
        let badge = shell.badge(for: route)
        Button {
            shell.go(route)
        } label: {
            RowLabel(symbol: route.symbol, title: route.title, rail: rail) {
                if let badge, !rail { NavBadgeView(badge: badge) }
            }
            .foregroundStyle(on ? GlassInk.primary : GlassInk.secondary)
            .overlay(alignment: .topTrailing) {
                // The rail keeps only the amber count, small, in the corner.
                if let badge, rail, badge.needsYou { NavBadgeView(badge: badge, compact: true).padding(2) }
            }
            .overlay(alignment: .bottom) {
                if route == .sessions, shell.isRunning, !rail {
                    LiveLine().padding(.leading, 36).padding(.trailing, 10).padding(.bottom, 5)
                }
            }
        }
        .buttonStyle(ShellButtonStyle(selected: on))
        .help("\(route.title) (\(route.key))")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A sidebar row's label: 36 pt tall, a 16 pt icon, the 13/500 name and whatever trails it. In the rail only the
/// icon shows, centred.
private struct RowLabel<Trailing: View>: View {
    let symbol: String
    let title: String
    let rail: Bool
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).coreFont(size: 14).frame(width: Space.s4)
            if !rail {
                Text(title).coreFont(size: MacTextSize.body, weight: .medium).lineLimit(1)
                Spacer(minLength: Space.s2)
                trailing
            }
        }
        .padding(.horizontal, rail ? 0 : 10)
        .frame(maxWidth: .infinity, alignment: rail ? .center : .leading)
        .frame(height: 36)
        .accessibilityElement(children: .combine)
    }
}

/// A shortcut shown quietly at the end of a row or a field ("⌘K").
struct KeyHint: View {
    let keys: String
    init(_ keys: String) { self.keys = keys }
    var body: some View {
        Text(keys).coreFont(size: MacTextSize.meta).monospacedDigit().foregroundStyle(ShellInk.tertiary)
            .accessibilityHidden(true)
    }
}
