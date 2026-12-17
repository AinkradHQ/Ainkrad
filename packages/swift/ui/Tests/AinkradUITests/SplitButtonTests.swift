import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing

@testable import AinkradUI

/// The split button is the button with a menu side: the main side is the same button, and each side takes its own
/// clicks.
@MainActor
struct SplitButtonTests {
    private func host<V: View>(_ view: V) -> NSHostingView<some View> {
        let host = NSHostingView(rootView: view.environment(\.coreKeycap, "⌘T").coreTheme())
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func bitmap(_ host: NSView) throws -> NSBitmapImageRep {
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    private var plain: some View {
        Button {
        } label: {
            Label("New Terminal", systemImage: "plus")
        }
        .buttonStyle(CoreButtonStyle(.prominent, size: .large))
    }

    private func split(menu: [CoreDropdownItem] = [], action: @escaping () -> Void = {}) -> some View {
        CoreSplitButton(
            "New Terminal", symbol: "plus", kind: .prominent, size: .large,
            menu: menu.isEmpty ? [CoreDropdownItem("Other") {}] : menu, menuLabel: "More", action: action)
    }

    /// Rendered with and without a menu: the main side draws exactly the button, up to its square inner corners, and
    /// the menu side only adds width.
    @Test func theMainSideIsTheButton() throws {
        let one = try bitmap(host(plain))
        let two = try bitmap(host(split()))
        #expect(two.pixelsHigh == one.pixelsHigh)
        #expect(two.pixelsWide > one.pixelsWide)
        let scale = one.pixelsWide / Int(host(plain).bounds.width)
        // A continuous corner bends over about 1.6 radii.
        let corner = Int(CoreButtonSize.large.radius * 1.6) * scale
        var differ = 0
        for x in 0..<(one.pixelsWide - corner) {
            for y in 0..<one.pixelsHigh where one.colorAt(x: x, y: y) != two.colorAt(x: x, y: y) { differ += 1 }
        }
        #expect(differ == 0)
    }

    /// A click on the main side runs the action; a click on the chevron opens the menu instead, and Return runs its
    /// first item.
    @Test func eachSideTakesItsOwnClick() async throws {
        var ran = 0
        var chose = 0
        let view = host(split(menu: [CoreDropdownItem("Other") { chose += 1 }]) { ran += 1 })
        let size = view.frame.size
        let window = NSWindow(
            contentRect: CGRect(x: -4000, y: -4000, width: size.width, height: size.height + 200),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        view.frame.origin = CGPoint(x: 0, y: 200)
        window.contentView = NSView(
            frame: CGRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size))
        window.contentView?.addSubview(view)
        window.makeKeyAndOrderFront(nil)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()

        func click(atX x: CGFloat) async throws {
            let point = CGPoint(x: x, y: 200 + size.height / 2)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
        }

        try await click(atX: Space.s4)
        try await until { ran == 1 }
        #expect(ran == 1 && chose == 0)

        try await click(atX: size.width - Space.s2)
        let enter = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: UInt16(kVK_Return)))
        // Return until the menu, opening, takes it and runs its first item.
        try await until {
            if chose == 0 { window.sendEvent(enter) }
            return chose == 1
        }
        #expect(ran == 1 && chose == 1)
    }

    /// Waits until `done`, looking every few milliseconds for at most two seconds; records a timeout.
    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<1000 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("timed out")
    }
}
