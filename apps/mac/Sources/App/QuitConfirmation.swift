import AinkradUI
import AppKit
import SwiftUI

/// "Quit Ainkrad?", over the whole window, as the old app asked: what keeps running, "Don't ask again", Cancel and
/// Quit. Return and Esc are answered by `QuitCoordinator`'s key monitor first, so they work wherever the keyboard is
/// (a note's page, a terminal); ⌘Q again quits.
struct QuitConfirmation: View {
    @Bindable var quit: QuitCoordinator

    var body: some View {
        ZStack {
            Scrim(opacity: Scrim.modal) { quit.cancel() }
            CoreSheet("Quit Ainkrad?", symbol: "power") {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text(
                        "AI Sessions and terminals keep running on their machines. Ainkrad picks them up when it opens."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    CoreCheckbox(
                        "Don’t ask again", detail: "You can turn it back on in Settings → General.",
                        isOn: $quit.dontAskAgain)
                }
            } footer: {
                CoreDialogFooter(
                    cancel: CoreAction("Cancel", key: .cancel) { quit.cancel() },
                    primary: CoreAction("Quit", key: .primary) { quit.quit() })
            }
        }
        .ignoresSafeArea()
    }
}

/// The window "Quit Ainkrad?" is drawn in: a clear panel over the main window, a level above it, so it sits over an
/// open modal too. It takes the keyboard while it is up: the note's page
/// or terminal that had it gets it back when the panel goes.
@MainActor
final class QuitPanel {
    private var panel: NSPanel?
    /// Keeps the panel on the window's frame as it resizes (a child window moves with its parent, but keeps its size),
    /// and puts it back after full screen starts or ends: the window moves to another Space and leaves its child
    /// behind, out of sight, while the dialog is still owed.
    private var follow: [any NSObjectProtocol] = []

    #if DEBUG
    /// The panel on screen (and its frame), for tests.
    var shown: NSPanel? { panel?.isVisible == true ? panel : nil }
    #endif

    func show(_ on: Bool, quit: QuitCoordinator, over window: NSWindow?) {
        guard on else {
            if let panel {
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            }
            panel = nil
            follow.forEach(NotificationCenter.default.removeObserver)
            follow = []
            return
        }
        guard let window, panel == nil else { return }
        let panel = KeyPanel(
            contentRect: window.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        // Not drawn (borderless): VoiceOver names the dialog by it.
        panel.title = "Quit Ainkrad?"
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.appearance = window.effectiveAppearance
        panel.contentView = NSHostingView(rootView: QuitConfirmation(quit: quit).coreTheme())
        window.addChildWindow(panel, ordered: .above)
        // After adding: a child window takes its parent's level.
        panel.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        // The keyboard only for the app in front: a copy in the background never takes it.
        if NSApp.isActive { panel.makeKeyAndOrderFront(nil) } else { panel.orderFront(nil) }
        self.panel = panel
        let number = window.windowNumber
        let center = NotificationCenter.default
        follow = [
            center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let frame = NSApp.window(withWindowNumber: number)?.frame else { return }
                    self?.panel?.setFrame(frame, display: true)
                }
            }
        ]
        for moved in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            follow.append(
                center.addObserver(forName: moved, object: window, queue: .main) { [weak self, weak quit] _ in
                    MainActor.assumeIsolated {
                        guard let self, let quit, let window = NSApp.window(withWindowNumber: number) else { return }
                        self.show(false, quit: quit, over: nil)
                        self.show(true, quit: quit, over: window)
                    }
                })
        }
    }

    /// Borderless panels don't take the keyboard by default: this one does (Tab and Space reach the box).
    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
}
