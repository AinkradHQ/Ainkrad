import AinkradUI
import AppKit
import SwiftUI

/// The whole window, as the approved desktop mockup (`Designs/rebuild/mac-shell/desktop.html`): the wallpaper, the
/// strip of screens (the desktop's greeting, then the windows) and the top bar over it. Apps open from the launcher.
struct ShellView: View {
    /// The size the mockup and the old Core app's desktop were drawn at: the window's first size, and the stage the
    /// greeting scales from.
    static let designSize = CGSize(width: 1440, height: 900)

    @Environment(ShellModel.self) private var shell
    @Environment(SetupModel.self) private var setup
    @Environment(LockModel.self) private var lock
    @Environment(HostsModel.self) private var hostsModel
    @Environment(UpdatesModel.self) private var updatesModel
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        @Bindable var shell = shell
        @Bindable var hosts = hostsModel
        @Bindable var updates = updatesModel
        ZStack(alignment: .top) {
            // Until this Mac has a Core, Setup sits on the wallpaper alone: no windows, no top bar.
            if !setup.visible {
                StripView()
                // An open dropdown dims the screen behind it (the top bar stays clear); a click on it closes the dropdown.
                Group {
                    if shell.openMenu != nil {
                        Scrim(opacity: Scrim.popup) { shell.openMenu = nil }.transition(.opacity)
                    }
                }
                .coreAnimation(Motion.out(Motion.ui), value: shell.openMenu != nil)
                TopBar()
            } else {
                Color.clear  // keeps the window's full size, so the wallpaper still fills it
            }
        }
        // Under the launcher or Settings, the windows and the top bar take no pointer: each mouse move over the launcher
        // hit-tested every hover area behind it (2026-12-28 trace). Not under a sheet: a window's sheets are drawn in the
        // strip, and their own dim already holds the pointer.
        .allowsHitTesting(!shell.launcherOpen && !shell.settingsOpen)
        // The strip and the top bar share one space, so a tab dragged from the bar lands on the strip.
        .overlay {
            if shell.settingsOpen { SettingsOverlay().transition(.opacity) }
        }
        .coreAnimation(Motion.out(Motion.ui), value: shell.settingsOpen)
        .frame(minWidth: 1100, idealWidth: Self.designSize.width, minHeight: 640, idealHeight: Self.designSize.height)
        .ignoresSafeArea()
        .background { DesktopWallpaper() }
        // Every modal, from any screen, drawn here over the whole window (`coreModal`); the launcher, Setup and the lock
        // stay above them.
        // Connect can start from anywhere (Terminals, the launcher), so the fingerprint card hangs here.
        .coreModal(item: $hosts.fingerprints) { _ in FingerprintSheet() }
        // What's New opens from the update toast too, wherever it shows.
        .coreModal(isPresented: $updates.showingNews) {
            if let release = updates.release { WhatsNewSheet(release: release) { updates.showingNews = false } }
        }
        .coreModalHost(dim: Scrim.modal) { shell.modalOpen = $0 }
        .overlay {
            if shell.launcherOpen { LauncherOverlay() }
        }
        .overlay {
            if setup.visible { SetupOverlay().transition(.opacity) }
        }
        .coreAnimation(Motion.out(Motion.ui), value: setup.visible)
        // Locked: the app is frosted past reading and set back a little, and the lock screen sits on it. Unlocking is one
        // motion: the lock lifts toward you and fades while the app comes forward and clears. Locking plays it back.
        // Reduce Motion: a fade only.
        .blur(radius: lock.state == .open ? 0 : 28)
        .scaleEffect(lock.state == .open || reduce ? 1 : 0.97)
        .overlay {
            if lock.locked {
                LockScreen().transition(reduce ? .opacity : .opacity.combined(with: .scale(scale: 1.04)))
            }
        }
        .coreAnimation(Motion.out(Motion.move), value: lock.state)
        .onChange(of: setup.visible || lock.locked, initial: true) { _, held in shell.locked = held }
        // Under the top bar: inside it, a toast sat on the tab titles.
        .coreToast($shell.toast, top: TopBar.height)
        .background(SwipeCatcher(active: shell.stripInFront) { shell.step($0) })
        .background(ShellKeys(shell: shell))
    }
}

/// The desktop: clear for now, "Good afternoon, Ahmed" and the launcher hint at the top centre, as the old Core app
/// (widgets come later). The name is the first name of the Mac account; without one it greets without a name. It rises
/// in when the desktop shows.
struct Greeting: View {
    /// What waits, in one line: "2 need you · 4 AI Sessions ready to review". Nil when nothing does: the desktop
    /// showed none of it (2027-01-01 walk).
    static func waits(needing: Int, ready: Int) -> String? {
        let parts = [
            needing > 0 ? "\(needing) need\(needing == 1 ? "s" : "") you" : nil,
            ready > 0 ? "\(ready) AI Session\(ready == 1 ? "" : "s") ready to review" : nil,
        ]
        .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// A waiting decision is not in AI Sessions: the bell lists all that waits, so it opens then.
    static func opensBell(_ asks: [ShellItem]) -> Bool { asks.contains { $0.decision != nil } }

    @Environment(ShellModel.self) private var shell
    @Environment(SetupModel.self) private var setup
    @ObservedObject private var shortcuts = ShortcutStore.shared
    @Environment(\.colorScheme) private var scheme
    @State private var shown = false

    private static let stage = ShellView.designSize

    var body: some View {
        GeometryReader { g in
            // The old Core app scaled its desktop from the design size to the screen; the greeting grows the same way.
            let scale = min(g.size.width / Self.stage.width, g.size.height / Self.stage.height)
            TimelineView(.everyMinute) { context in
                let greeting = ShellModel.greeting(context.date)
                VStack(spacing: Space.s2) {
                    Text(ShellModel.firstName.map { "\(greeting), \($0)" } ?? greeting)
                        .coreFont(size: MacTextSize.greeting, weight: .semibold)
                        .accessibilityAddTraits(.isHeader)
                    // Until this Mac has a Core, the keys wait (`ShellModel.locked`), so the hint waits too.
                    if !setup.visible, let keys = shortcuts.combo(.goTo)?.display {
                        HStack(spacing: Space.s2) {
                            Text("Press")
                            CoreKeycap(keys)
                            Text("to open the launcher.")
                        }
                        .coreFont(size: MacTextSize.row)
                        .opacity(0.85)
                    }
                    if !setup.visible, let waits = Self.waits(needing: shell.asks?.count ?? 0, ready: shell.ready) {
                        let bell = Self.opensBell(shell.asks ?? [])
                        Button(waits) {
                            if bell { shell.openMenu = .asks } else { shell.go(.sessions) }
                        }
                        .buttonStyle(CoreButtonStyle(.plain))
                        .coreFont(size: MacTextSize.row)
                        .help(bell ? "See what needs you" : "Open AI Sessions")
                    }
                    if !setup.visible { GetStarted().padding(.top, Space.s6) }
                }
                .foregroundStyle(GlassInk.primary)
                .shadow(
                    color: scheme == .dark ? Color(red: 0, green: 0.05, blue: 0.18).opacity(0.65) : .white.opacity(0.6),
                    radius: 12, y: 1
                )
                .scaleEffect(scale, anchor: .top)
            }
            .frame(maxWidth: .infinity)
            // A quarter of the way down, as the old Core app (`greetingTop`: 24 % of the screen).
            .padding(.top, g.size.height * 0.24)
            .coreRise(shown, 0)
        }
        // It steps back behind the Settings overlay, so it never shows through the glass.
        .onAppear { shown = shell.desktopInFront }
        .onChange(of: shell.desktopInFront) { _, front in shown = front }
    }
}
