import AinkradUI
import AppKit
import SwiftUI

/// The one bar across the top (approved mockup `Designs/rebuild/mac-shell/desktop.html`). No background: it floats on
/// the wallpaper. Left, a tab for each window on the screen; right, the strip map, the status icons (no
/// text: colour and motion say the state, the details open in a dropdown), and the A mark. Go to or do has no
/// icon: ⌘K opens it.
struct TopBar: View {
    /// As the old Core app's bar: a large control plus room above and below.
    nonisolated static let height: CGFloat = MacSize.controlLg + Space.s5
    @Environment(ShellModel.self) private var shell
    @State private var fullScreen = false
    /// Full screen: the pointer is in the lights' corner, so they show and the tabs make room for them.
    @State private var lightsShown = false

    var body: some View {
        HStack(spacing: Space.s1) {
            // In a window the tabs start past the lights. In full screen, as in Safari, the lights are hidden and the tabs
            // take their place, sliding aside when the lights show.
            TabRow().padding(.leading, !fullScreen || lightsShown ? MainWindow.lightsInset : Space.s4)
            Spacer(minLength: Space.s3)
            StripMap().padding(.trailing, 6)
            ForEach(StatusMenu.allCases, id: \.self) { StatusIcon(menu: $0) }
            Image("AinkradMark").resizable().scaledToFit().frame(width: 18, height: 18)
                .frame(width: MacSize.controlMd, height: MacSize.controlMd)
                .help("Ainkrad")
                .accessibilityLabel("Ainkrad")
        }
        .padding(.trailing, Space.s4)
        .frame(height: Self.height)
        .overlay(alignment: .leading) {
            if fullScreen {
                FullScreenLights { shown in
                    withAnimation(Motion.out(Motion.ui)) { lightsShown = shown }
                }
                .frame(width: MainWindow.lightsInset, height: Self.height)
            }
        }
        .coreAnimation(Motion.out(Motion.ui), value: fullScreen)
        .onAppear { fullScreen = NSApp.mainWindow?.styleMask.contains(.fullScreen) ?? false }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in
            fullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in
            // At once: the window's own lights come back as full screen ends, and two sets must never show together.
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                fullScreen = false
                lightsShown = false
            }
        }
    }
}

// MARK: Tabs

/// The windows on the screen, together in one glass group as in the old Core app: click a tab to focus its window (in
/// full screen, to fill the screen with it), × to close it, drag it to move or stack the window. The open tab's
/// highlight glides between tabs; another screen's tabs crossfade in. The desktop has no tabs and no group.
private struct TabRow: View {
    @Environment(ShellModel.self) private var shell
    @Namespace private var highlight

    var body: some View {
        let tabs = shell.strip.tabs
        ZStack(alignment: .leading) {
            HStack(spacing: Space.s1) {
                ForEach(tabs, id: \.self) { app in
                    WindowTab(app: app, highlight: highlight).transition(.opacity.combined(with: .offset(y: -3)))
                }
            }
            .id(shell.strip.page)
            .transition(.opacity)
        }
        .padding(Space.s1)
        .coreGlass(radius: Radius.cardMac)
        .opacity(tabs.isEmpty ? 0 : 1)
        .coreAnimation(Motion.out(Motion.ui), value: tabs)
        .coreAnimation(Motion.out(Motion.ui), value: shell.route)
    }
}

private struct WindowTab: View {
    let app: Route
    let highlight: Namespace.ID
    @Environment(ShellModel.self) private var shell
    /// Its tooltip shows the close keys.
    @ObservedObject private var shortcuts = ShortcutStore.shared
    @State private var hover = false

    var body: some View {
        let on = shell.route == app
        HStack(spacing: Space.s2) {
            Image(systemName: app.symbol).coreFont(size: MacTextSize.body, weight: .medium)
            Text(app.title).coreFont(size: MacTextSize.body, weight: on ? .semibold : .regular).lineLimit(1)
            // The close button's slot: always there, so hover never moves the tab.
            Color.clear.frame(width: Self.close, height: Self.close)
        }
        .foregroundStyle(on ? GlassInk.primary : GlassInk.secondary)
        .padding(.leading, Space.s3)
        .padding(.trailing, Space.s1)
        .frame(height: MacSize.controlMd)
        .background { CoreSelectionFill(selected: on, hover: hover, id: "open", glide: highlight) }
        // The handle lies over the whole tab, the close button over the handle.
        .overlay {
            DragHandle(
                changed: { shell.dragging(app, by: $0, at: $1) }, ended: { shell.endDrag() },
                tapped: { shell.focusWindow(app) })
        }
        .overlay(alignment: .trailing) {
            Button {
                shell.close(app)
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: Self.close, height: Self.close)
            }
            .buttonStyle(CoreQuietButtonStyle(radius: 4))
            .foregroundStyle(on ? GlassInk.primary : GlassInk.secondary)
            .opacity(hover ? 0.8 : 0)
            .allowsHitTesting(hover)
            .help(ShellShortcut.closeWindow.help)
            .accessibilityLabel("Close \(app.title)")
            .padding(.trailing, Space.s1)
        }
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .animation(Motion.out(Motion.hover), value: on)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(app.title)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { shell.focusWindow(app) }
    }

    private static let close: CGFloat = 20
}

// MARK: Strip map

/// A small map of the strip: one bar per column, screens apart; the focused column brightest, the rest of the screen
/// in view lit. A click opens the overview.
private struct StripMap: View {
    @Environment(ShellModel.self) private var shell
    /// Its tooltip shows the overview keys.
    @ObservedObject private var shortcuts = ShortcutStore.shared

    var body: some View {
        let strip = shell.strip
        let places = strip.places
        HStack(spacing: 4) {
            piece(width: 30, focused: strip.focused == nil, inView: strip.page == 0)
            ForEach(Array(strip.columns.enumerated()), id: \.element.id) { i, column in
                piece(
                    width: 30 * column.width, focused: strip.focused.map(column.apps.contains) ?? false,
                    inView: places[i].page == strip.page
                )
                .padding(.leading, i == 0 || places[i].page != places[i - 1].page ? 4 : 0)
            }
        }
        .padding(.horizontal, Space.s2)
        .frame(height: MacSize.controlMd)
        .coreAnimation(Motion.out(Motion.move), value: strip)
        .contentShape(Rectangle())
        .onTapGesture { shell.toggleOverview() }
        .help("Screen \(strip.page + 1) of \(strip.pageCount). \(ShellShortcut.overview.help)")
        .accessibilityElement()
        .accessibilityLabel("Screen \(strip.page + 1) of \(strip.pageCount)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { shell.toggleOverview() }
    }

    private func piece(width: CGFloat, focused: Bool, inView: Bool) -> some View {
        coreShape(3).fill(inView ? GlassInk.primary : GlassInk.tertiary)
            .frame(width: width, height: 10)
            .opacity(focused ? 1 : inView ? 0.55 : 0.6)
    }
}

// MARK: Status

/// One status icon: colour and motion for the state, its dropdown under it.
private struct StatusIcon: View {
    let menu: StatusMenu
    @Environment(ShellModel.self) private var shell
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let look = StatusLook(menu, shell)
        Button {
            shell.openMenu = shell.openMenu == menu ? nil : menu
        } label: {
            BarSymbol(symbol: look.symbol, tint: look.tint)
                .modifier(BellRing(on: look.ring && !reduce))
                .overlay(alignment: .bottomTrailing) {
                    if let dot = look.dot {
                        StatusDot(color: dot, size: 7, breathe: reduce ? nil : look.breathe, state: look.state)
                            .offset(x: -4, y: -4)
                            .transition(.opacity)
                    }
                }
                .animation(Motion.out(Motion.ui), value: look.state)
        }
        .buttonStyle(CoreQuietButtonStyle(selected: shell.openMenu == menu))
        .help(look.label)
        .accessibilityLabel(look.label)
        .overlay(alignment: .topTrailing) {
            if shell.openMenu == menu {
                glance.fixedSize().offset(y: MacSize.controlMd + Space.s2).coreModalEntrance()
            }
        }
    }

    @ViewBuilder private var glance: some View {
        switch menu {
        case .machines: MachinesGlance()
        case .running: RunningGlance()
        case .asks: BellGlance()
        case .core: CoreGlance()
        }
    }
}

/// A top bar icon's glyph and its room, as in the old Core app: 15 pt in a 36 pt wide button, so the icons sit evenly.
private struct BarSymbol: View {
    let symbol: String
    var tint: Color = GlassInk.primary

    var body: some View {
        Image(systemName: symbol).coreFont(size: MacTextSize.title)
            .foregroundStyle(tint)
            .frame(width: 36, height: MacSize.controlMd)
    }
}

/// What a status icon shows for the shell's current state. Unknown counts stay quiet: grey, no dot.
struct StatusLook {
    var symbol: String
    var tint: Color = GlassInk.secondary
    var dot: Color?
    /// Seconds per breath, for a live state.
    var breathe: Double?
    var ring = false
    var label: String
    /// Changes whenever the state does, so the dot can pop.
    var state = ""

    @MainActor init(_ menu: StatusMenu, _ shell: ShellModel) {
        switch menu {
        case .machines:
            symbol = Route.machines.symbol
            label = "Machines"
            if let online = shell.machinesOnline, let total = shell.machinesTotal, total > 0 {
                dot = online == total ? GlassInk.green : online > 0 ? GlassInk.amber : GlassInk.red
                label = "Machines: \(online) of \(total) online"
                state = "\(online)/\(total)"
            } else {
                tint = GlassInk.tertiary
            }
        case .running:
            symbol = Route.sessions.symbol
            let running = shell.running?.count ?? 0
            label =
                running == 0
                ? "No AI Sessions running" : running == 1 ? "1 AI Session running" : "\(running) AI Sessions running"
            if running > 0 {
                dot = GlassInk.live
                breathe = 1.8
                state = "live"
            } else {
                tint = GlassInk.tertiary
            }
        case .asks:
            symbol = "bell"
            let asks = shell.asks?.count ?? 0
            label = asks == 0 ? "Nothing needs you" : "\(asks) need you"
            if asks > 0 {
                tint = GlassInk.amberInk
                dot = GlassInk.amber
                ring = true
                state = "asks"
            } else {
                tint = GlassInk.tertiary
            }
        case .core:
            symbol = "server.rack"
            label = "\(shell.coreName.map { "\($0) Core" } ?? "Core"): \(shell.link.label)"
            dot = shell.link == .notConnected ? nil : shell.link.color
            breathe = shell.link == .reconnecting ? 0.9 : nil
            state = shell.link.label
        }
    }
}

/// Something needs you: the bell rings softly every few seconds.
private struct BellRing: ViewModifier {
    let on: Bool
    @State private var rings = 0

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: 0.0, trigger: rings) { bell, angle in
                bell.rotationEffect(.degrees(angle), anchor: .top)
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(14, duration: 0.12)
                    CubicKeyframe(-12, duration: 0.14)
                    CubicKeyframe(6, duration: 0.12)
                    CubicKeyframe(-3, duration: 0.1)
                    CubicKeyframe(0, duration: 0.12)
                }
            }
            .task(id: on) {
                guard on else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    rings += 1
                    try? await Task.sleep(for: .seconds(3))
                }
            }
    }
}
