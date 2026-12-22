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
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        @Bindable var shell = shell
        ZStack(alignment: .top) {
            StripView()
            // An open dropdown dims the screen behind it (the top bar stays clear); a click on it closes the dropdown.
            Group {
                if shell.openMenu != nil { Scrim(opacity: Scrim.popup) { shell.openMenu = nil }.transition(.opacity) }
            }
            .coreAnimation(Motion.out(Motion.ui), value: shell.openMenu != nil)
            TopBar()
        }
        // The strip and the top bar share one space, so a tab dragged from the bar lands on the strip.
        .overlay {
            if shell.settingsOpen { SettingsOverlay().transition(.opacity) }
        }
        .coreAnimation(Motion.out(Motion.ui), value: shell.settingsOpen)
        .frame(minWidth: 1100, idealWidth: Self.designSize.width, minHeight: 640, idealHeight: Self.designSize.height)
        .ignoresSafeArea()
        .background { DesktopWallpaper() }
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
        .modifier(SheetDim())
        .coreToast($shell.toast)
        .background(SwipeCatcher(active: shell.stripInFront) { shell.step($0) })
        .background(ShellKeys(shell: shell))
    }
}

/// The desktop: clear for now, "Good afternoon, Ahmed" and the launcher hint at the top centre, as the old Core app
/// (widgets come later). The name is the first name of the Mac account; without one it greets without a name. It rises
/// in when the desktop shows.
struct Greeting: View {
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

/// Dims the main window while a sheet is attached to it (every modal, from any screen): macOS sheets don't, and the dim
/// says the window waits for the sheet. It follows the window's own sheet notifications, so no screen has to report.
private struct SheetDim: ViewModifier {
    @State private var dimmed = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if dimmed { Scrim(opacity: Scrim.modal) {}.allowsHitTesting(false).transition(.opacity) }
            }
            .coreAnimation(Motion.out(Motion.ui), value: dimmed)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willBeginSheetNotification)) { note in
                if Self.isMain(note) { dimmed = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { note in
                guard Self.isMain(note), let window = note.object as? NSWindow else { return }
                // A sheet that opens another as it ends (a confirm after a form) keeps the dim.
                DispatchQueue.main.async { dimmed = window.attachedSheet != nil }
            }
    }

    private static func isMain(_ note: Notification) -> Bool {
        guard let window = note.object as? NSWindow else { return false }
        return window === MainWindow.window
    }
}
