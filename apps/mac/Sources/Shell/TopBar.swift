import AinkradUI
import AppKit
import SwiftUI

/// The one bar across the top (approved mockup `Designs/rebuild/mac-shell/desktop.html`). No background: it floats on
/// the wallpaper. Left, a tab for each window on the screen; right, the strip map, the status icons (no
/// text: colour and motion say the state, the details open in a dropdown). Go to or do has no
/// icon: ⌘K opens it.
struct TopBar: View {
    /// As the old Core app's bar: a large control plus room above and below.
    nonisolated static let height: CGFloat = MacSize.controlLg + Space.s5
    @Environment(ShellModel.self) private var shell
    /// Full screen: the pointer is in the lights' corner, so they show and the tabs make room for them.
    @State private var lightsShown = false

    var body: some View {
        HStack(spacing: Space.s1) {
            // In a window the tabs start past the lights. In full screen, as in Safari, the lights are hidden and the tabs
            // take their place, sliding aside when the lights show.
            TabRow().padding(.leading, !shell.fullScreen || lightsShown ? MainWindow.lightsInset : Space.s4)
            Spacer(minLength: Space.s3)
            StripMap().padding(.trailing, 6)
            AwayChip()
            ForEach(StatusMenu.allCases, id: \.self) { StatusIcon(menu: $0) }
        }
        .padding(.trailing, Space.s4)
        .frame(height: Self.height)
        .overlay(alignment: .leading) {
            if shell.fullScreen {
                FullScreenLights { shown in
                    withAnimation(Motion.out(Motion.ui)) { lightsShown = shown }
                }
                .frame(width: MainWindow.lightsInset, height: Self.height)
            }
        }
        .coreAnimation(Motion.out(Motion.ui), value: shell.fullScreen)
        .onAppear { shell.fullScreen = NSApp.mainWindow?.styleMask.contains(.fullScreen) ?? false }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in
            shell.fullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in
            // At once: the window's own lights come back as full screen ends, and two sets must never show together.
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                shell.fullScreen = false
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
        .coreAnimation(Motion.out(Motion.ui), value: shell.strip.focused)
    }
}

private struct WindowTab: View {
    let app: AppWindow
    let highlight: Namespace.ID
    @Environment(ShellModel.self) private var shell
    /// Its tooltip shows the close keys.
    @ObservedObject private var shortcuts = ShortcutStore.shared
    @State private var hover = false
    /// The name being typed, while the tab is renamed (double-click).
    @State private var draft: String?
    @FocusState private var typing: Bool

    var body: some View {
        let on = shell.strip.focused == app
        HStack(spacing: Space.s2) {
            Image(systemName: app.app.symbol).coreFont(size: MacTextSize.body, weight: .medium)
            if let draft {
                TextField(app.title, text: Binding(get: { draft }, set: { self.draft = $0 }))
                    .textFieldStyle(.plain)
                    .coreFont(size: MacTextSize.body, weight: .semibold)
                    .focused($typing)
                    .frame(maxWidth: Self.widest)
                    .fixedSize()
                    .onSubmit(save)
                    .onAppear { typing = true }
                    .onChange(of: typing) { _, now in if !now { save() } }
                    .coreEscape {
                        self.draft = nil
                        return true
                    }
                    .accessibilityLabel("Window name")
            } else {
                Text(shell.title(app)).coreFont(size: MacTextSize.body, weight: on ? .semibold : .regular)
                    .lineLimit(1).frame(maxWidth: Self.widest, alignment: .leading)
            }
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
                tapped: { shell.focusWindow(app) }, doubleTapped: { draft = shell.title(app) }
            )
            .allowsHitTesting(draft == nil)
        }
        .help("Double-click to rename")
        .overlay(alignment: .trailing) {
            Button {
                shell.close(app)
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: Self.close, height: Self.close)
            }
            .buttonStyle(CoreQuietButtonStyle(radius: 4))
            .foregroundStyle(on ? GlassInk.primary : GlassInk.secondary)
            // The front window's close always shows, quietly: hover-only, closing read as ⌘W only (2026-12-25 walk).
            .opacity(hover ? 0.8 : on ? 0.4 : 0)
            .allowsHitTesting(hover || on)
            .help(ShellShortcut.closeWindow.help)
            .accessibilityLabel("Close \(shell.title(app))")
            .padding(.trailing, Space.s1)
        }
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .animation(Motion.out(Motion.hover), value: on)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(shell.title(app))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { shell.focusWindow(app) }
        .accessibilityAction(named: "Rename") { draft = shell.title(app) }
        // Clicking another window or leaving this tab's row (another screen) ends the rename, keeping what was typed:
        // a click on something that takes no focus doesn't end the field's editing by itself.
        .onChange(of: shell.strip.focused) { save() }
        .onDisappear(perform: save)
    }

    /// Return or a click elsewhere keeps the name typed; Esc keeps the old one.
    private func save() {
        guard let draft else { return }
        shell.rename(app, to: draft)
        self.draft = nil
    }

    private static let close: CGFloat = 20
    /// The widest a name shows; a longer one ends in "…".
    private static let widest = Space.s8 * 6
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
        // Says what the bars are: a new user read them as two meaningless pills (2026-12-25 walk).
        .help(
            "Your open windows, one bar each, on screen \(strip.page + 1) of \(strip.pageCount). Click for the "
                + ShellShortcut.overview.help
        )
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

/// One status icon, as in the old Core app: a white glyph; running work is a count badge, and a problem or something
/// that needs you is a small square at its top right (Ahmed, 2026-12-22). The bell rings while something needs you.
private struct StatusIcon: View {
    let menu: StatusMenu
    @Environment(ShellModel.self) private var shell
    @Environment(UpdatesModel.self) private var updates

    var body: some View {
        let look = StatusLook(menu, shell, updates)
        Button {
            shell.openMenu = shell.openMenu == menu ? nil : menu
        } label: {
            Group {
                // Something needs you: the bell rings softly every few seconds, on Core Animation; still under Reduce
                // Motion and while the window can't be seen (`CoreLayerLoop`).
                if look.ring {
                    CoreLayerLoop(.bellSwing) { BarSymbol(symbol: look.symbol) }
                        .frame(width: BarSymbol.width, height: MacSize.controlMd)
                } else {
                    BarSymbol(symbol: look.symbol)
                }
            }
            .overlay(alignment: .topTrailing) {
                if look.badge > 0 {
                    CountBadge(look.badge, compact: true).offset(x: Space.half, y: -Space.half).transition(.opacity)
                } else if let mark = look.mark {
                    StatusDot(color: mark, size: StatusDot.small, state: look.state)
                        .offset(x: -Space.s2, y: Space.s1h)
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
struct BarSymbol: View {
    let symbol: String
    static let width: CGFloat = 36

    var body: some View {
        Image(systemName: symbol).coreFont(size: MacTextSize.title)
            .foregroundStyle(GlassInk.primary)
            .frame(width: Self.width, height: MacSize.controlMd)
    }
}

/// What a status icon shows for the shell's current state. All is well, or not known yet: the glyph alone.
struct StatusLook {
    var symbol: String
    /// Running AI Sessions, as a number on the icon.
    var badge = 0
    /// The small square: something needs you (red), or machines or Core are in trouble (amber or red).
    var mark: Color?
    var ring = false
    var label: String
    /// Changes whenever the state does, so the badge and the square fade.
    var state = ""

    @MainActor init(_ menu: StatusMenu, _ shell: ShellModel, _ updates: UpdatesModel) {
        switch menu {
        case .machines:
            symbol = Route.machines.symbol
            label = "Machines"
            if let online = shell.machinesOnline, let total = shell.machinesTotal, total > 0 {
                mark = online == total ? nil : online > 0 ? GlassInk.amber : GlassInk.red
                label = "Machines: \(online) of \(total) online"
                state = "\(online)/\(total)"
            }
        case .running:
            symbol = Route.sessions.symbol
            let running = shell.running?.count ?? 0
            label =
                running == 0
                ? "No AI Sessions running" : running == 1 ? "1 AI Session running" : "\(running) AI Sessions running"
            badge = running
            state = "\(running)"
        case .asks:
            symbol = "bell"
            let asks = shell.asks?.count ?? 0
            label = asks == 0 ? "Nothing needs you" : asks == 1 ? "1 needs you" : "\(asks) need you"
            if asks > 0 {
                mark = GlassInk.red
                ring = true
                state = "asks"
            }
        case .core:
            symbol = "server.rack"
            label = "\(shell.coreName.map { "\($0) Core" } ?? "Core"): \(shell.link.label)"
            mark = shell.link == .connected || shell.link == .notConnected ? nil : shell.link.color
            state = shell.link.label
            // Connected: the square says what updates are doing (the approved `updates-bar` mockup).
            guard shell.link == .connected, let update = UpdateGlance(updates) else { return }
            (mark, label, state) = (update.mark, "\(label) · \(update.label)", update.label)
        }
    }
}
