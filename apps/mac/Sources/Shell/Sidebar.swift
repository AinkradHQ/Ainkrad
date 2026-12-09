import AinkradUI
import SwiftUI

/// The sidebar island: the window's traffic lights and the labels toggle on top, the four screens, then Settings and
/// the Core link at the bottom. Collapses to a 60 pt icon rail (⌃⌘S).
struct Sidebar: View {
    @Binding var rail: Bool
    @Environment(ShellModel.self) private var shell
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
            LinkRow(link: shell.link, rail: rail)
        }
        .padding(.vertical, Space.s3)
        .padding(.horizontal, Space.s2)
        .frame(width: rail ? Self.railWidth : Self.width)
        .frame(maxHeight: .infinity)
        .coreFrame(radius: Radius.pane)
        .coreAnimation(Motion.out(Motion.move), value: rail)
    }

    /// The window's own traffic lights sit in the empty space at the left (`MainWindow` moves them there).
    private var chrome: some View {
        HStack(spacing: Space.s2) {
            if !rail { Spacer(minLength: 0) }
            Button {
                rail.toggle()
            } label: {
                Image(systemName: "sidebar.left").coreFont(size: MacTextSize.body)
                    .foregroundStyle(GlassInk.secondary)
                    .frame(width: MacSize.controlMd, height: MacSize.controlMd)
            }
            .buttonStyle(ShellButtonStyle())
            .help(rail ? "Show labels (⌃⌘S)" : "Hide labels (⌃⌘S)")
            .accessibilityLabel(rail ? "Show labels" : "Hide labels")
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: MacSize.controlMd)
        .padding(.horizontal, rail ? 0 : Space.s2)
        .padding(.bottom, Space.s2)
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

/// The Core link: a small square in the state's colour, "Home Core" and the state in words.
private struct LinkRow: View {
    let link: CoreLink
    let rail: Bool

    private var color: Color {
        switch link {
        case .connected: GlassInk.green
        case .reconnecting: GlassInk.amber
        case .updateCore: GlassInk.red
        case .notConnected: ShellInk.tertiary
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            coreShape(2).fill(color).frame(width: Space.s2, height: Space.s2)
                .frame(width: Space.s4)
                .coreAnimation(Motion.out(Motion.ui), value: link)
            if !rail {
                Text("Home Core").foregroundStyle(GlassInk.secondary).fixedSize()
                Spacer(minLength: Space.s1)
                Text(link.label).coreFont(size: 12).foregroundStyle(ShellInk.tertiary).lineLimit(1)
            }
        }
        .padding(.horizontal, rail ? 0 : 10)
        .frame(maxWidth: .infinity, alignment: rail ? .center : .leading)
        .frame(height: 36)
        .help("Home Core: \(link.label)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Home Core, \(link.label)")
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
