import AppKit
import SwiftUI

/// The main window's AppKit side: the system traffic lights moved into the sidebar island, native full screen at
/// launch, and "Always full screen" (Settings, General) bringing it back when it leaves. Nothing blocks resizing or
/// leaving full screen while that setting is off.
struct MainWindow: NSViewRepresentable {
    static let alwaysFullScreenKey = "mac.alwaysFullScreen"

    func makeNSView(context: Context) -> NSView { WindowHook() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    @MainActor private static weak var window: NSWindow?

    /// The sidebar went to the rail or back: the lights hide in the rail, as in the mockup.
    @MainActor static func railChanged(_ rail: Bool) {
        if let window { placeLights(window, hidden: rail) }
    }

    @MainActor static var alwaysFullScreen: Bool { UserDefaults.standard.bool(forKey: alwaysFullScreenKey) }

    /// The setting was switched on while the window is not in full screen: go there now.
    @MainActor static func settingChanged() {
        if alwaysFullScreen, let window, !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
    }

    // MARK: Traffic lights

    /// Where the sidebar's chrome row puts the lights: 16 pt window edge + 8 pt island padding + 8 pt row padding, and
    /// the row's centre 16 + 12 + 14 pt from the top.
    private static let lightsX: CGFloat = 32
    private static let lightsCentreY: CGFloat = 42
    private static let lightsStep: CGFloat = 20

    /// Moves the standard buttons by growing their titlebar container (the way Electron's `trafficLightPosition` does
    /// it). Full screen keeps the system's own placement.
    @MainActor static func placeLights(_ window: NSWindow, hidden: Bool) {
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let buttons = kinds.compactMap { window.standardWindowButton($0) }
        for button in buttons { button.isHidden = hidden }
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
                    x: lightsX - (size.width - 12) / 2 + CGFloat(i) * lightsStep,
                    y: (frame.height - size.height) / 2))
        }
    }

    // MARK: Full screen

    @MainActor fileprivate static func attach(_ window: NSWindow) {
        self.window = window
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.collectionBehavior.insert(.fullScreenPrimary)
        let rail = UserDefaults.standard.bool(forKey: "shell.rail")
        placeLights(window, hidden: rail)
        let center = NotificationCenter.default
        for name in [
            NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
            NSWindow.didExitFullScreenNotification,
        ] {
            center.addObserver(forName: name, object: window, queue: .main) { note in
                let exited = note.name == NSWindow.didExitFullScreenNotification
                MainActor.assumeIsolated {
                    guard let window = Self.window else { return }
                    placeLights(window, hidden: UserDefaults.standard.bool(forKey: "shell.rail"))
                    if exited && alwaysFullScreen { window.toggleFullScreen(nil) }
                }
            }
        }
        #if DEBUG
        if CommandLine.arguments.contains("-shellPreview") {
            FileHandle.standardError.write(Data("ainkrad.window \(window.windowNumber)\n".utf8))
            NSApp.activate()
            // `-shellOpen settings`: open Settings for its screenshot and name its window.
            if UserDefaults.standard.string(forKey: "shellOpen") == "settings" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    MainActor.assumeIsolated {
                        // The app menu's "Settings…" (⌘,), as a person would choose it.
                        if let menu = NSApp.mainMenu?.items.first?.submenu,
                            let at = menu.items.firstIndex(where: { $0.keyEquivalent == "," })
                        {
                            menu.performActionForItem(at: at)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            MainActor.assumeIsolated {
                                let settings = NSApp.windows.first { $0.isVisible && $0 !== Self.window }
                                let number = settings?.windowNumber ?? 0
                                FileHandle.standardError.write(Data("ainkrad.settings \(number)\n".utf8))
                            }
                        }
                    }
                }
            }
        }
        if CommandLine.arguments.contains("-shellNoFullScreen") {
            // The mockup's size, for side-by-side screenshots.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated {
                    Self.window?.setContentSize(NSSize(width: 1440, height: 900))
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

private final class WindowHook: NSView {
    private var attached = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !attached else { return }
        attached = true
        MainWindow.attach(window)
    }
}
