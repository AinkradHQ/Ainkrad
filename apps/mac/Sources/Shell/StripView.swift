import AinkradUI
import SwiftUI

/// The strip (`Strip`, laid out by `StripLayout`): the desktop's greeting on page 0, then every window at its place.
/// Windows are drawn flat, keyed by app, so any change glides each one from where it was to where it lands: a split,
/// a close, a move or a stack. Full screen grows the window over its screen while the rest fade; the overview zooms
/// every screen out into a named grid and a click picks a window. Reduce Motion turns the glides into the short shell
/// fade.
struct StripView: View {
    @Environment(ShellModel.self) private var shell
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// While full screen switches windows, the one leaving stays under the new one until it has landed.
    @State private var leaving: AppWindow?

    var body: some View {
        GeometryReader { g in
            let strip = shell.strip
            let layout = StripLayout(size: g.size, strip: strip)
            ZStack(alignment: .topLeading) {
                if strip.overview {
                    DesktopTile(frame: layout.desktop) { shell.focusWindow(nil) }
                    NewScreenTile(frame: layout.arranged(layout.newScreen))
                    ForEach(0..<strip.pageCount, id: \.self) { page in
                        ScreenName(page: page, frame: layout.nameBand(page), scale: layout.overviewScale)
                    }
                }
                Greeting().frame(width: g.size.width, height: g.size.height).allowsHitTesting(!strip.overview)
                    .accessibilityHidden(strip.overview)
                ForEach(layout.windows, id: \.app) { item in
                    let frame = frame(of: item.app, item.frame, layout)
                    let seen = seen(item.app, frame, layout, width: g.size.width)
                    window(
                        item.app, frame: frame, scale: zoom(layout), tiled: tiled(item.app, layout, width: g.size.width)
                    )
                    // A window on another page, or under a full-screen one, runs no loops and takes no pointer: every
                    // mouse move hit-tested the hover areas of every window on the strip (2026-12-28 trace). In the
                    // overview no window runs loops: each is a picture there.
                    .corePausesLoops(!seen || strip.overview)
                    .allowsHitTesting(seen)
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .offset(
                x: strip.overview ? layout.overviewShift.width : -layout.pageOffset,
                y: strip.overview ? layout.overviewShift.height : 0
            )
            .scaleEffect(zoom(layout))
            .coreAnimation(Motion.out(Motion.move), value: strip)
            .coreAnimation(Motion.out(Motion.move), value: shell.drag == nil)
            .overlay(alignment: .topLeading) { DropHint(target: shell.dropTarget) }
            .onAppear { shell.stripSize = g.size }
            .onChange(of: g.size) { _, size in shell.stripSize = size }
            .onChange(of: strip.zoomed) { old, new in switched(from: old, to: new) }
        }
    }

    /// Whether `app`'s window can be seen: in the overview every one; else shown and on the page in view.
    private func seen(_ app: AppWindow, _ frame: CGRect, _ layout: StripLayout, width: CGFloat) -> Bool {
        let strip = shell.strip
        if strip.overview { return true }
        guard strip.zoomed == nil || app == strip.zoomed || app == leaving else { return false }
        return Self.onPage(frame, offset: layout.pageOffset, width: width)
    }

    /// Whether a window at `frame` (strip coordinates) shows on the page `offset` points along.
    nonisolated static func onPage(_ frame: CGRect, offset: CGFloat, width: CGFloat) -> Bool {
        frame.maxX - offset > 0 && frame.minX - offset < width
    }

    private func zoom(_ layout: StripLayout) -> CGFloat { shell.strip.overview ? layout.overviewScale : 1 }

    /// Whether `app` shares its screen with another window (and none is full screen): then the focused one's rim
    /// brightens.
    private func tiled(_ app: AppWindow, _ layout: StripLayout, width: CGFloat) -> Bool {
        guard shell.strip.zoomed == nil, width > 0, let own = layout.windows.first(where: { $0.app == app }) else {
            return false
        }
        let page = Int(own.frame.midX / width)
        return layout.windows.contains { $0.app != app && Int($0.frame.midX / width) == page }
    }

    /// One window at `frame`. A dragged one follows the pointer: the strip is drawn at `scale`, so the pointer's travel
    /// is divided by it. In the overview a window is picked with a click, or dragged by anywhere on it.
    private func window(_ app: AppWindow, frame: CGRect, scale: CGFloat, tiled: Bool) -> some View {
        let strip = shell.strip
        let dragged = shell.drag?.app == app ? shell.drag : nil
        let shown = strip.zoomed == nil || app == strip.zoomed || app == leaving
        let screen = (strip.column(of: app).map { strip.places[$0].page } ?? 0) + 1
        return WindowSurface(app: app, focused: strip.focused == app && !strip.overview, tiled: tiled || strip.overview)
            // In the overview a window is a picture of itself: its own buttons take no click and no VoiceOver press.
            .allowsHitTesting(!strip.overview)
            .accessibilityHidden(strip.overview)
            .frame(width: frame.width, height: frame.height)
            .overlay {
                if strip.overview {
                    OverviewPick(name: "\(shell.title(app)), screen \(screen)") { shell.focusWindow(app) }
                        .overlay(alignment: .bottom) {
                            HStack(spacing: Space.s1) {
                                Image(systemName: app.app.symbol)
                                Text(shell.title(app)).lineLimit(1).truncationMode(.middle)
                            }
                            .coreFont(size: MacTextSize.body, weight: .medium)
                            .foregroundStyle(GlassInk.primary)
                            .padding(.horizontal, Space.s2)
                            .padding(.vertical, Space.s1)
                            .coreFrame(radius: Radius.cardMac)
                            // A long name stays inside its window as it shows.
                            .frame(maxWidth: frame.width * scale)
                            // Read at the window's own size, whatever the overview's zoom.
                            .scaleEffect(1 / scale, anchor: .bottom)
                            .padding(.bottom, Space.s4)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                        .overlay {
                            DragHandle(
                                grab: shell.canDrag, changed: { shell.dragging(app, by: $0, at: $1) },
                                ended: { shell.endDrag() }, tapped: { shell.focusWindow(app) })
                        }
                } else {
                    DragHandle(
                        option: true, changed: { shell.dragging(app, by: $0, at: $1) }, ended: { shell.endDrag() })
                }
            }
            // Its sheets centre on it and dim it alone (D6).
            .coreModalArea(dim: Scrim.modal) { shell.modalOpen = $0 }
            .modifier(WindowGrip(app: app, enabled: shell.canDrag && !strip.overview, dragging: dragged != nil))
            .scaleEffect(dragged == nil || reduce ? 1 : 0.96)
            .offset(
                x: frame.minX + (dragged?.translation.width ?? 0) / scale,
                y: frame.minY + (dragged?.translation.height ?? 0) / scale
            )
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .zIndex(dragged != nil ? 3 : app == strip.zoomed ? 2 : app == leaving ? 1 : 0)
            .simultaneousGesture(TapGesture().onEnded { shell.focusWindow(app) })
            .transition(.opacity.combined(with: .offset(y: coreMove(reduce, 12))))
    }

    /// A window's frame: its tile, or, while its screen is full screen, the whole screen. Every window of that screen
    /// holds it, so a tab only swaps which one shows: the new one slides in from its side of the tabs (24 pt, as in
    /// the mockup) over the old one, and nothing resizes.
    private func frame(of app: AppWindow, _ tile: CGRect, _ layout: StripLayout) -> CGRect {
        let strip = shell.strip
        if strip.overview { return layout.arranged(tile) }
        guard let zoomed = strip.zoomed, let at = strip.tabs.firstIndex(of: app),
            let shown = strip.tabs.firstIndex(of: zoomed)
        else { return tile }
        let side: CGFloat = app == zoomed || app == leaving ? 0 : at < shown ? -1 : 1
        return layout.fullScreen.offsetBy(dx: side * 24, dy: 0)
    }

    /// Full screen moved from one window to another: keep the old one under the new until the new one has landed.
    private func switched(from old: AppWindow?, to new: AppWindow?) {
        guard let old, new != nil else { return }
        leaving = old
        Task {
            try? await Task.sleep(for: .seconds(Motion.move))
            if leaving == old { leaving = nil }
        }
    }
}

/// One window on the strip: an app's screen on its window background (Settings → Appearance → Window background, or the
/// app's own), so its header and controls read over any wallpaper (Ahmed, 2026-12-22). No title bar: its tab in the top
/// bar names it. A thin rim sets it off from the wallpaper; the focused one beside others has a brighter one.
struct WindowSurface: View {
    let app: AppWindow
    var focused = false
    /// Beside another window on its screen (or in the overview).
    var tiled = false
    @Environment(ShellModel.self) private var shell
    @Environment(WindowLookPrefs.self) private var windowLook
    @Environment(AppWindows.self) private var windows

    var body: some View {
        screen.environment(\.appWindow, app)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .foregroundStyle(GlassInk.primary)
            .background { AppSurfaceFill(windowLook.look(for: app.app.rawValue), radius: Radius.pane) }
            .clipShape(coreShape(Radius.pane))
            .overlay {
                coreShape(Radius.pane)
                    .strokeBorder(
                        focused && tiled
                            ? GlassInk.adaptive(.white.opacity(0.26), day: .white.opacity(0.95))
                            : GlassInk.adaptive(.white.opacity(0.12), day: .white.opacity(0.75)), lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .shadow(color: GlassInk.shade(0.22), radius: 18, y: 6)
            .coreAnimation(Motion.out(Motion.ui), value: tiled)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(shell.title(app))
            .accessibilityAddTraits(focused ? .isSelected : [])
    }

    @ViewBuilder private var screen: some View {
        switch app.app {
        case .home: EmptyView()
        case .sessions:
            SessionsScreen().environment(windows.sessions(app)).environment(windows.panelTerminals(app))
        case .projects: ProjectsScreen()
        case .machines: MachinesScreen()
        case .terminals: TerminalsScreen().environment(windows.terminals(app))
        case .hosts: HostsScreen()
        case .lore: LoreScreen()
        case .decisions: DecisionsScreen()
        case .brain: BrainScreen()
        case .settings: SettingsView()
        }
    }
}

/// The desktop in the overview: a quiet framed tile under its greeting, picked like a window.
private struct DesktopTile: View {
    let frame: CGRect
    let action: () -> Void

    var body: some View {
        OverviewTile(frame: frame) { OverviewPick(name: "\(Route.home.title), screen 1", action: action) }
    }
}

/// A screen's name over its windows in the overview, numbered as the top bar counts them.
private struct ScreenName: View {
    let page: Int
    let frame: CGRect
    let scale: CGFloat

    var body: some View {
        Text(page == 0 ? Route.home.title : "Screen \(page + 1)")
            // Read at the title's size, but never taller than its band: with three rows it touched the window above.
            .coreFont(size: min(MacTextSize.title / scale, frame.height * 0.7), weight: .semibold)
            .foregroundStyle(GlassInk.primary)
            .lineLimit(1)
            .padding(.bottom, Space.s1)
            .frame(width: frame.width, height: frame.height, alignment: .bottomLeading)
            .offset(x: frame.minX, y: frame.minY)
            .transition(.opacity)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The overview's last tile: a quiet frame after the last screen. A window dropped on it gets a screen of its own.
private struct NewScreenTile: View {
    let frame: CGRect

    var body: some View {
        OverviewTile(frame: frame) {
            // Drawn at the overview's zoom (about 40%), so the words are sized to read at that scale.
            VStack(spacing: Space.s4) {
                Image(systemName: "plus").font(.system(size: 88, weight: .light))
                Text("New screen").coreFont(size: 52, weight: .semibold)
                Text("Drop a tile here").coreFont(size: 32).foregroundStyle(GlassInk.secondary)
            }
            .foregroundStyle(GlassInk.primary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One of the overview's own tiles (the desktop, the new screen) at `frame`: the windows' glass, lighter, so it reads as
/// a screen on a dark wallpaper and a light one.
private struct OverviewTile<Content: View>: View {
    let frame: CGRect
    @ViewBuilder let content: Content

    private static var glass: Double { 0.55 }

    var body: some View {
        Color.clear
            .coreFrame(radius: Radius.pane)
            .opacity(Self.glass)
            .overlay { content }
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .transition(.opacity)
    }
}

/// In the overview, a window (or the desktop) is one big button: hover rims it, a click goes there.
private struct OverviewPick: View {
    /// What VoiceOver calls the button: the window and its screen.
    let name: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        coreShape(Radius.pane)
            .fill(Color.clear)
            .contentShape(coreShape(Radius.pane))
            .overlay {
                coreShape(Radius.pane).strokeBorder(.white.opacity(hover ? 0.5 : 0), lineWidth: 2)
            }
            .onTapGesture(perform: action)
            .onHover { hover = $0 }
            .animation(Motion.out(Motion.hover), value: hover)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}

/// Where a dragged window would land: a bar between columns, or a rim over the window it would stack with.
private struct DropHint: View {
    let target: StripLayout.DropTarget?
    @Environment(\.corePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        if let target {
            let tint = palette.accent.fill
            Group {
                switch target.action {
                case .move:
                    coreShape(2).fill(tint)
                case .stack, .newScreen:
                    coreShape(Radius.pane).fill(tint.opacity(0.18))
                        .overlay { coreShape(Radius.pane).strokeBorder(tint, lineWidth: 1.5) }
                }
            }
            .frame(width: target.hint.width, height: target.hint.height)
            .offset(x: target.hint.minX, y: target.hint.minY)
            .allowsHitTesting(false)
            .animation(reduce ? nil : Motion.out(Motion.ui), value: target)
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }
}

/// The grip on a window's top edge, as in the old Core app: it shows while the pointer is over the window (and stays
/// while held), with the grab hand. Drag it to move the window; the tab and ⌥-drag do the same.
private struct WindowGrip: ViewModifier {
    let app: AppWindow
    let enabled: Bool
    let dragging: Bool
    @Environment(ShellModel.self) private var shell
    @State private var hovering = false
    @State private var gripHover = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if enabled && (dragging || hovering) {
                    coreShape(2.5).fill(GlassInk.primary.opacity(gripHover || dragging ? 0.75 : 0.4))
                        .frame(width: gripHover || dragging ? 64 : 44, height: 5)
                        .padding(.vertical, Space.s2)
                        .padding(.horizontal, Space.s6)
                        .overlay {
                            DragHandle(
                                grab: true, changed: { shell.dragging(app, by: $0, at: $1) },
                                ended: { shell.endDrag() },
                                tapped: { shell.focusWindow(app) })
                        }
                        .onHover { gripHover = $0 }
                        .help("Drag to move this tile")
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .onHover { hovering = $0 }
            .animation(Motion.out(Motion.hover), value: hovering)
            .animation(.spring(duration: 0.2), value: gripHover)
    }
}
