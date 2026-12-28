import AppKit
import SwiftUI

/// The main window's AppKit side: the system traffic lights moved into the top bar's left end, native full screen at
/// launch, and "Always full screen" (Settings → Appearance) bringing it back when it leaves. Nothing blocks resizing or
/// leaving full screen while that setting is off.
struct MainWindow: NSViewRepresentable {
    static let alwaysFullScreenKey = "mac.alwaysFullScreen"

    func makeNSView(context: Context) -> NSView { WindowHook() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    @MainActor private(set) static weak var window: NSWindow?

    @MainActor static var alwaysFullScreen: Bool { UserDefaults.standard.bool(forKey: alwaysFullScreenKey) }

    /// The setting was switched on while the window is not in full screen: go there now.
    @MainActor static func settingChanged() {
        if alwaysFullScreen, let window, !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
    }

    // MARK: Traffic lights

    /// The lights sit at the top bar's left end: 16 pt from the edge, centred on the bar.
    static let lightsX: CGFloat = 16
    private static let lightsCentreY = TopBar.height / 2
    static let lightsStep: CGFloat = 20
    static let lightSize: CGFloat = 12
    /// Where the top bar's own content may start in a window: past the three lights and a gap.
    static let lightsInset = lightsX + 2 * lightsStep + lightSize + 16

    /// Moves the standard buttons by growing their titlebar container (the way Electron's `trafficLightPosition` does
    /// it). Full screen keeps the system's own placement.
    @MainActor static func placeLights(_ window: NSWindow) {
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let buttons = kinds.compactMap { window.standardWindowButton($0) }
        guard !window.styleMask.contains(.fullScreen), let first = buttons.first,
            let container = first.superview?.superview
        else { return }
        var frame = container.frame
        frame.size.height = lightsCentreY * 2
        frame.origin.y = window.frame.height - frame.height
        container.frame = frame
        for (i, button) in buttons.enumerated() {
            let size = button.frame.size
            button.setFrameOrigin(
                NSPoint(
                    x: lightsX - (size.width - lightSize) / 2 + CGFloat(i) * lightsStep,
                    y: (frame.height - size.height) / 2))
        }
    }

    // MARK: Full screen

    /// In full screen the system's title bar and menu bar would slide down over the top bar when the pointer reaches the
    /// top edge, with the lights in them. They stay hidden instead, as in the old Core app, and the top bar holds the
    /// system's own lights (`FullScreenLights`) where they sit in a window. Menu commands stay on their shortcuts.
    /// Checked on every activation, because the options only hold while the app is frontmost, and set when they differ.
    @MainActor private static func hideChrome(_ window: NSWindow) {
        let hidden: NSApplication.PresentationOptions = [.fullScreen, .hideDock, .hideMenuBar]
        // Set only when they differ: each set is a screen change, and SwiftUI lays the whole window out again for it.
        guard window.styleMask.contains(.fullScreen), NSApp.presentationOptions != hidden else { return }
        NSApp.presentationOptions = hidden
    }

    @MainActor fileprivate static func attach(_ window: NSWindow) {
        self.window = window
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.collectionBehavior.insert(.fullScreenPrimary)
        placeLights(window)
        let center = NotificationCenter.default
        for name in [
            NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
            NSWindow.didExitFullScreenNotification,
        ] {
            center.addObserver(forName: name, object: window, queue: .main) { note in
                let exited = note.name == NSWindow.didExitFullScreenNotification
                MainActor.assumeIsolated {
                    guard let window = Self.window else { return }
                    placeLights(window)
                    if exited && alwaysFullScreen { window.toggleFullScreen(nil) }
                }
            }
        }
        // macOS lays a single light out again on its own (minimize, when its enabled state changes around full screen),
        // so each one is put back whenever its frame moves. Placing it where it already is posts nothing, so no loop.
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(kind) else { continue }
            button.postsFrameChangedNotifications = true
            center.addObserver(forName: NSView.frameDidChangeNotification, object: button, queue: .main) { _ in
                MainActor.assumeIsolated { if let window = Self.window { placeLights(window) } }
            }
        }
        // Through full screen, from its start to its very end, the window's own lights stay hidden: the top bar holds
        // the full-screen ones, and two sets must never show at once.
        for (name, hidden) in [
            (NSWindow.willEnterFullScreenNotification, true), (NSWindow.didExitFullScreenNotification, false),
        ] {
            center.addObserver(forName: name, object: window, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard let window = Self.window else { return }
                    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                        window.standardWindowButton(kind)?.isHidden = hidden
                    }
                    placeLights(window)
                }
            }
        }
        // The options are full screen's only; leaving it gives the menu bar and the Dock back.
        center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { NSApp.presentationOptions = [] }
        }
        for (name, object) in [
            (NSWindow.didEnterFullScreenNotification, window as AnyObject?),
            (NSApplication.didBecomeActiveNotification, nil),
        ] {
            center.addObserver(forName: name, object: object, queue: .main) { _ in
                MainActor.assumeIsolated { if let window = Self.window { hideChrome(window) } }
            }
        }
        #if DEBUG
        if CommandLine.arguments.contains("-shellPreview") {
            FileHandle.standardError.write(Data("ainkrad.window \(window.windowNumber)\n".utf8))
            if Self.background {
                // A measuring copy is never seen (`keepHidden`) and never goes full screen. Pictures come from the
                // debug channel (`DebugSnapshot`), which draws the window without showing it.
                Self.keepHidden(window)
                return
            }
            NSApp.activate()
        }
        if CommandLine.arguments.contains("-shellNoFullScreen") {
            // The mockup's size, for side-by-side screenshots.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated {
                    Self.window?.setContentSize(ShellView.designSize)
                    Self.window?.center()
                }
            }
            return
        }
        #endif
        // Opens in full screen at every launch; entering needs the window on screen first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                if let window = Self.window, !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            }
        }
    }
}

#if DEBUG
extension MainWindow {
    /// `-shellPreview -shellBackground`: a copy for measuring or pictures, never on screen.
    @MainActor static var background: Bool {
        CommandLine.arguments.contains("-shellPreview") && CommandLine.arguments.contains("-shellBackground")
    }

    /// Kept hidden: the app hides at launch and again whenever anything unhides it, so no window, sheet, panel or menu of
    /// it is ever on screen, and it never comes forward. A hidden app's views still update, so it
    /// measures like a window in front. Sized as full screen sizes it, so the layout is the one the app shows.
    @MainActor static func keepHidden(_ window: NSWindow?) {
        NSApp.hide(nil)
        if let window { window.setContentSize(NSScreen.main?.frame.size ?? ShellView.designSize) }
        guard !hiding else { return }
        hiding = true
        NotificationCenter.default.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main)
        {
            _ in
            MainActor.assumeIsolated { NSApp.hide(nil) }
        }
    }

    @MainActor private static var hiding = false
}
#endif

private final class WindowHook: NSView {
    private var attached = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !attached else { return }
        attached = true
        MainWindow.attach(window)
    }
}
