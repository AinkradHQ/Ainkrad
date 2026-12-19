import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Scrolled to its end, a note's last line sits above the dock (the full one and the compact one at 640), never under
/// it: measured in a real window off the screen.
@MainActor
struct LoreDockRoomTests {
    private func textViews(in view: NSView) -> [NSTextView] {
        (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(textViews)
    }

    @Test(arguments: [CGFloat(1400), 900, 640])
    func theLastLineEndsAboveTheDock(width: CGFloat) async throws {
        let model = LoreModel(source: PreviewLoreSource(), defaults: Scratch().defaults, pending: .memory)
        model.open("rel")
        try await Task.sleep(for: .milliseconds(100))
        let root = LoreScreen().environment(model).environment(ShellModel(defaults: Scratch().defaults)).coreTheme()
            .frame(width: width, height: 700)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 700), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(600))

        let text = try #require(textViews(in: host).first { $0.isEditable })
        let scroll = try #require(text.enclosingScrollView)
        let manager = try #require(text.layoutManager)
        let container = try #require(text.textContainer)
        manager.ensureLayout(for: container)
        // To the end, as far as the scroll view goes.
        text.scroll(NSPoint(x: 0, y: text.frame.height - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(100))

        let last = manager.lineFragmentUsedRect(forGlyphAt: max(0, manager.numberOfGlyphs - 1), effectiveRange: nil)
        let line = last.offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        let lineInWindow = text.convert(line, to: nil)
        let scrollInWindow = scroll.convert(scroll.bounds, to: nil)
        // Window coordinates grow upward: the line's bottom is its minY; the dock's top is the page's bottom (the
        // scroll view's) plus the dock's margin and height.
        let dockTop = scrollInWindow.minY + LoreLayout.underDock
        #expect(lineInWindow.minY >= dockTop, "the last line ends \(dockTop - lineInWindow.minY) pt under the dock")
        // And it is on screen: the scroll view's visible part holds it.
        #expect(lineInWindow.maxY <= scrollInWindow.maxY)
    }
}
