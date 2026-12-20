import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Lore's top bar in a real window off the screen: a live resize folds it as a window opened at that width would be.
@MainActor
struct LoreTopBarTests {
    /// Lets a window draw (an animation-free wait for its layout to settle; only the render tests use it).
    private func draw(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    /// Lore on the page `rel`, in a window `width` wide, off the screen.
    private func window(width: CGFloat, model: LoreModel, page: CGFloat? = nil) -> (NSWindow, NSHostingView<some View>)
    {
        let screen = Group {
            if let page { LorePage(width: LoreWidth(page), pageWidth: page) } else { LoreScreen() }
        }
        let root = screen.environment(model).environment(ShellModel(defaults: Scratch().defaults)).coreTheme()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 700), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        return (window, host)
    }

    /// The window's top bar (its first 64 pt) as pixels. The hosting view is flipped: the top is at y 0.
    private func topBar(_ host: NSView) throws -> Data {
        let strip = CGRect(x: 0, y: host.isFlipped ? 0 : host.bounds.height - 64, width: host.bounds.width, height: 64)
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: strip))
        host.cacheDisplay(in: strip, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    /// L-3: a window narrowed from 1400 to 556 while open draws the top bar of a 556 pt page (⌘K's field folded to its
    /// icon, New Note inside), not the wide one cut off.
    @Test func aLiveResizeFoldsTheTopBar() async throws {
        let resized = await opened()
        resized.open("rel")
        let fresh = await opened()
        fresh.open("rel")
        await until { resized.currentID == "rel" && fresh.currentID == "rel" }
        let (big, bigHost) = window(width: 1400, model: resized)
        defer { big.close() }
        await draw(500)
        big.setContentSize(CGSize(width: 556, height: 700))
        await draw(700)
        let (small, smallHost) = window(width: 556, model: fresh, page: 556)
        defer { small.close() }
        await draw(700)
        #expect(bigHost.bounds.width == 556)
        #expect(try topBar(bigHost) == topBar(smallHost))
    }

    private func opened() async -> LoreModel {
        let model = LoreModel(source: FakeLoreSource(), defaults: Scratch().defaults, pending: .memory)
        model.start()
        await until { model.currentID != nil }
        return model
    }
}
