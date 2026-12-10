import AinkradUI
import AppKit
import SwiftUI

/// The traffic lights in full screen: the system's own buttons (`NSWindow.standardWindowButton(_:for:)`), placed where
/// `MainWindow.placeLights` puts them in a window, so they look and behave as in a window (and as Safari's in full
/// screen). Minimize is greyed, as Safari shows it in full screen (see `disabledMinimize`). As in Safari, they stay hidden until the pointer
/// comes to their corner, then fade in, and fade out when it leaves.
extension View {
    /// For an overlay that darkens the whole window (Setup, Settings): in full screen the lights live in the top bar,
    /// under the dark screen, so a second set sits on top and close / leave full screen stay as bright as ever. In a
    /// window the system's own lights are above it already.
    func keepsFullScreenLights() -> some View { modifier(LightsOnTop()) }
}

private struct LightsOnTop: ViewModifier {
    @Environment(ShellModel.self) private var shell

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            if shell.fullScreen {
                FullScreenLights { _ in }.frame(width: MainWindow.lightsInset, height: TopBar.height)
            }
        }
    }
}

struct FullScreenLights: NSViewRepresentable {
    let shown: (Bool) -> Void

    func makeNSView(context: Context) -> LightsView { LightsView() }
    func updateNSView(_ nsView: LightsView, context: Context) { nsView.shown = shown }
}

final class LightsView: NSView {
    var shown: (Bool) -> Void = { _ in }
    private var buttons: [NSView] = []
    /// The pointer is over the three lights: they show their symbols.
    private var inside = false {
        didSet { buttons.forEach { $0.needsDisplay = true } }
    }
    /// The pointer is in the lights' corner: they show.
    private var near = false {
        didSet {
            guard near != oldValue else { return }
            let show = near
            shown(show)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = show ? 0.18 : 0.3
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                buttons.forEach { $0.animator().alphaValue = show ? 1 : 0 }
            }
        }
    }

    /// The greyed minimize is a picture: drawn again when night and day change.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard let window, let image = Self.disabledMinimize(window) else { return }
        for case let view as NSImageView in buttons { view.image = image }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, buttons.isEmpty else { return }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for kind in kinds {
            let button: NSView
            if kind == .miniaturizeButton {
                guard let image = Self.disabledMinimize(window) else { continue }
                button = NSImageView(image: image)
                button.frame.size = image.size
            } else {
                guard let light = NSWindow.standardWindowButton(kind, for: window.styleMask) else { continue }
                light.target = window
                light.action =
                    kind == .closeButton
                    ? #selector(NSWindow.performClose(_:)) : #selector(NSWindow.toggleFullScreen(_:))
                button = light
            }
            button.alphaValue = 0
            addSubview(button)
            buttons.append(button)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        for (i, button) in buttons.enumerated() {
            let size = button.frame.size
            let x = MainWindow.lightsX - (size.width - MainWindow.lightSize) / 2 + CGFloat(i) * MainWindow.lightsStep
            button.setFrameOrigin(NSPoint(x: x, y: (bounds.height - size.height) / 2))
        }
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        let group = buttons.reduce(NSRect.null) { $0.union($1.frame) }
        guard !group.isNull else { return }
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
        addTrackingArea(NSTrackingArea(rect: group, options: options, owner: self, userInfo: ["group": true]))
        addTrackingArea(NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { set(event, true) }
    override func mouseExited(with event: NSEvent) { set(event, false) }

    private func set(_ event: NSEvent, _ on: Bool) {
        if event.trackingArea?.userInfo?["group"] != nil { inside = on } else { near = on }
    }

    /// Minimize does nothing in full screen, and a disabled minimize button draws nothing inside a full-screen window.
    /// Safari shows it grey, so the system's own disabled button is drawn in a window that is not full screen and shown
    /// as a picture, in this window's appearance.
    private static func disabledMinimize(_ window: NSWindow) -> NSImage? {
        guard
            let button = NSWindow.standardWindowButton(
                .miniaturizeButton, for: window.styleMask.subtracting(.fullScreen))
        else { return nil }
        button.isEnabled = false
        let holder = NSWindow(
            contentRect: NSRect(origin: .zero, size: button.frame.size), styleMask: .borderless, backing: .buffered,
            defer: true)
        holder.isReleasedWhenClosed = false
        holder.appearance = window.effectiveAppearance
        holder.contentView?.addSubview(button)
        button.setFrameOrigin(.zero)
        guard let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { return nil }
        button.cacheDisplay(in: button.bounds, to: rep)
        let image = NSImage(size: button.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    /// AppKit asks a light's superview whether the pointer is over the group, to show all three symbols together as
    /// the title bar does.
    @objc func _mouseInGroup(_ button: NSButton) -> Bool { inside }

    /// Only the lights take clicks; the rest of the corner belongs to the tabs under it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
