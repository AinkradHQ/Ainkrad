import AinkradKit
import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// The real screen (SwiftTerm) end to end, short of Core: a well in a window attached to a local WebSocket server that sends what Core sends; its text, clipboard, font, letterbox and Ended bar.
@MainActor
struct TerminalScreenTests: TerminalFixtures {
    /// Sized here, and sized by another device (letterboxed), as in the live walk.
    @Test(arguments: [true, false])
    func theScreenInTheWindowShowsTheReplayAndLiveOutput(mine: Bool) async throws {
        let server = try FrameServer(frames: [
            .text(#"{"t":"size","cols":120,"rows":34,"mine":\#(mine)}"#),
            .binary(Data(repeating: 0, count: 8) + Data("REPLAYED LINE\r\n".utf8)),
            .text(#"{"t":"live","offset":15}"#),
            .binary(Data([0, 0, 0, 0, 0, 0, 0, 15]) + Data("LIVE PROMPT $ ".utf8)),
        ])
        let port = try await server.start()
        let scratch = Scratch()
        let stores = CoreStores()
        let now = Date.now
        stores.runners.load([
            Runner(
                id: "m1", name: "lab-box", platform: "linux-x86_64", online: true, agents: [], version: "1",
                lastSeenAt: now)
        ])
        stores.terminals.load([
            Terminal(
                id: "trm_1", runnerId: "m1", folder: .init(kind: .home), title: "zsh", state: .running, createdAt: now,
                updatedAt: now)
        ])
        let core = CoreConnection(endpoint: try CoreEndpoint("http://127.0.0.1:\(port)"), token: "test")
        let model = TerminalsModel(stores: stores, defaults: scratch.defaults) { core }
        let item = try #require(model.item("trm_1"))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        // A window made in code frees itself on close by default; ARC then released it a second time (a crash).
        window.isReleasedWhenClosed = false
        let shell = ShellModel(defaults: scratch.defaults)
        func host(_ id: String) -> some View {
            TerminalWell(item: item).id(id).environment(model).environment(shell).frame(width: 900, height: 600)
        }
        let hosting = NSHostingView(rootView: AnyView(host("a")))
        window.contentView = hosting
        defer {
            model.link("trm_1")?.detach()
            window.close()
            server.stop()
        }
        let link = try #require(model.link("trm_1"))
        let surface = try #require(link.surface as? TerminalSurface)
        for _ in 0..<500 where !surface.visibleText().contains("LIVE PROMPT") {
            try await Task.sleep(for: .milliseconds(10))
        }
        // The screen in the window is the one fed, and it holds both.
        #expect(surface.view.window === window)
        #expect(surface.visibleText().contains("REPLAYED LINE"))
        #expect(surface.visibleText().contains("LIVE PROMPT"))
        #expect(link.stats.held == 0 && !link.stats.sizing && link.stats.fed == link.stats.received)
        // SwiftUI rebuilds the screen: the view it shows is still the one fed.
        hosting.rootView = AnyView(host("b"))
        hosting.layoutSubtreeIfNeeded()
        for _ in 0..<300 where surface.view.window !== window { try await Task.sleep(for: .milliseconds(5)) }
        #expect(surface.view.window === window && surface.view.superview != nil)
        #expect(surface.view.frame.width > 0 && surface.visibleText().contains("LIVE PROMPT"))
    }

    /// One well, switched from a running terminal with output to an ended one never attached here (the rail, ⌘N,
    /// list → open and a split pane all reuse the well): the ended one's screen is its own, empty.
    @Test func aWellSwitchedToAnotherTerminalShowsOnlyThatTerminalsScreen() async throws {
        let server = try FrameServer(frames: [
            .text(#"{"t":"size","cols":80,"rows":24,"mine":true}"#), .text(#"{"t":"live","offset":0}"#),
            .binary(Data(repeating: 0, count: 8) + Data("hello from A".utf8)),
        ])
        let port = try await server.start()
        let scratch = Scratch()
        let stores = CoreStores()
        let now = Date.now
        stores.runners.load([
            Runner(
                id: "m1", name: "lab-box", platform: "linux-x86_64", online: true, agents: [], version: "1",
                lastSeenAt: now)
        ])
        stores.terminals.load([
            Terminal(
                id: "A", runnerId: "m1", folder: .init(kind: .home), title: "A", state: .running, createdAt: now,
                updatedAt: now),
            Terminal(
                id: "B", runnerId: "m1", folder: .init(kind: .home), title: "B", state: .ended, reason: .exited,
                exitCode: 1, createdAt: now, updatedAt: now),
        ])
        let core = CoreConnection(endpoint: try CoreEndpoint("http://127.0.0.1:\(port)"), token: "test")
        let model = TerminalsModel(stores: stores, defaults: scratch.defaults) { core }
        let shown = Shown(model.item("A")!)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: SwitchedWell(shown: shown).environment(model)
                .environment(ShellModel(defaults: scratch.defaults)).frame(width: 900, height: 600))
        defer {
            model.allLinks.forEach { $0.link.detach() }
            window.close()
            server.stop()
        }
        let a = try #require(model.link("A")?.surface as? TerminalSurface)
        for _ in 0..<500 where !a.visibleText().contains("hello from A") { try await Task.sleep(for: .milliseconds(5)) }
        #expect(a.view.window === window)

        shown.item = model.item("B")!
        var b: TerminalSurface?
        for _ in 0..<500 {
            b = model.allLinks.first { $0.link.id == "B" }?.link.surface as? TerminalSurface
            if b?.view.window === window { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let screen = try #require(b)
        #expect(screen.view.window === window && a.view.window == nil)
        #expect(!screen.visibleText().contains("hello from A"))
        #expect(screen.view.superview?.subviews.count == 1)
    }

    @Test func aSnapshotOfAScreenShowsItsText() throws {
        let surface = TerminalSurface()
        surface.apply(TerminalStyle())
        surface.container.frame = CGRect(x: 0, y: 0, width: 400, height: 160)
        surface.container.layoutSubtreeIfNeeded()
        surface.feed(Data("HELLO WORLD █████\r\n".utf8), history: false)
        let image = surface.container.snapshot()
        let rep = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init))
        let background = TerminalColors.ns(TerminalTheme.graphite.colors.background).usingColorSpace(.sRGB)!
        var ink = 0
        for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(c.brightnessComponent - background.brightnessComponent) > 0.3 { ink += 1 }
            }
        }
        #expect(ink > 50)
    }

    /// Settings → Terminals → Background: solid paints the theme's colour; see-through leaves empty cells clear for the
    /// fill behind, while an inverse cell still paints its own.
    @Test(arguments: [SurfaceMode.solid, .blurred])
    func aSeeThroughScreenLeavesEmptyCellsClear(mode: SurfaceMode) throws {
        var style = TerminalStyle()
        style.look = CoreLook(mode: mode, opacity: 0.5, blur: 1)
        let surface = TerminalSurface()
        surface.apply(style)
        surface.container.frame = CGRect(x: 0, y: 0, width: 400, height: 160)
        surface.container.layoutSubtreeIfNeeded()
        surface.feed(Data("\u{1B}[7m INVERSE \u{1B}[0m\r\n".utf8), history: false)
        let rep = try #require(
            surface.container.snapshot().cgImage(forProposedRect: nil, context: nil, hints: nil)
                .map(NSBitmapImageRep.init))
        // Points to pixels at the snapshot's own scale: 2 on a Retina screen, 1 on CI's.
        let scale = CGFloat(rep.pixelsWide) / surface.container.frame.width
        let pixel = { (x: CGFloat, y: CGFloat) in rep.colorAt(x: Int(x * scale), y: Int(y * scale)) }
        let empty = try #require(rep.colorAt(x: rep.pixelsWide - 20, y: rep.pixelsHigh - 20))
        #expect(empty.alphaComponent == (mode == .solid ? 1 : 0))
        let inverse = try #require(pixel(Space.s4 + 2, Space.s3 + 2))
        #expect(inverse.alphaComponent == 1)
    }

    @Test func replayedHistoryNeverWritesTheClipboard() {
        let board = NSPasteboard.general
        let kept = board.string(forType: .string)
        defer {
            board.clearContents()
            if let kept { board.setString(kept, forType: .string) }
        }
        board.clearContents()
        board.setString("before", forType: .string)
        let surface = TerminalSurface()
        surface.apply(TerminalStyle())
        // OSC 52, "c" clipboard, base64 of "replayed".
        surface.feed(Data("\u{1b}]52;c;cmVwbGF5ZWQ=\u{07}".utf8), history: true)
        #expect(board.string(forType: .string) == "before")
        surface.feed(Data("\u{1b}]52;c;bGl2ZQ==\u{07}".utf8), history: false)
        #expect(board.string(forType: .string) == "live")
    }

    @Test func aHugeClipboardWriteIsIgnored() {
        let board = NSPasteboard.general
        let kept = board.string(forType: .string)
        defer {
            board.clearContents()
            if let kept { board.setString(kept, forType: .string) }
        }
        board.clearContents()
        board.setString("before", forType: .string)
        let surface = TerminalSurface()
        surface.apply(TerminalStyle())
        let huge = Data(repeating: UInt8(ascii: "a"), count: TerminalMetrics.osc52Most + 1).base64EncodedString()
        surface.feed(Data("\u{1b}]52;c;\(huge)\u{07}".utf8), history: false)
        #expect(board.string(forType: .string) == "before")
    }

    @Test func theLetterboxHoldsEveryColumnOfTheSize() async throws {
        let surface = TerminalSurface()
        surface.apply(TerminalStyle())
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1600, height: 1000), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = surface.view
        surface.layoutMode(.letterbox(cols: 100, rows: 30))
        surface.layoutNow()
        try await until { surface.size.cols == 100 }
        #expect(surface.size.cols == 100 && surface.size.rows == 30)
    }

    @Test func theBundledNerdFontRegistersAndResolvesByName() throws {
        BundledFonts.register()
        let regular = try #require(NSFont(name: BundledFonts.meslo, size: 12))
        #expect(regular.familyName == "MesloLGS NF")
        let bold = NSFontManager.shared.convert(regular, toHaveTrait: .boldFontMask)
        #expect(bold.fontName == "MesloLGS-NF-Bold")
        // A powerline glyph (U+E0B0) is in it.
        var glyph = CGGlyph(0)
        var unit = UniChar(0xE0B0)
        #expect(CTFontGetGlyphsForCharacters(regular as CTFont, &unit, &glyph, 1) && glyph != 0)
        #expect(TerminalFont.meslo.font(12).fontName == BundledFonts.meslo && TerminalFont.allCases.first == .meslo)
    }

    @Test func anEndedTerminalOpensToTheEndedBar() throws {
        let scratch = Scratch()
        let stores = CoreStores()
        let now = Date.now
        stores.runners.load([
            Runner(
                id: "m1", name: "lab-box", platform: "linux-x86_64", online: true, agents: [], version: "1",
                lastSeenAt: now)
        ])
        stores.terminals.load([
            Terminal(
                id: "trm_9", runnerId: "m1", folder: .init(kind: .home), title: "exit 1", state: .ended,
                reason: .exited,
                exitCode: 1, createdAt: now, updatedAt: now)
        ])
        let model = TerminalsModel(stores: stores, defaults: scratch.defaults) { nil }
        let item = try #require(model.item("trm_9"))
        #expect(Cover(item: item, link: nil) == .ended(TerminalExit(reason: "exited", code: 1)))
        let hosting = NSHostingView(
            // Settings → Terminals from the scratch defaults, not the test host's (a see-through look there paints no well).
            rootView: TerminalWell(item: item).environment(model).environment(ShellModel(defaults: scratch.defaults))
                .defaultAppStorage(scratch.defaults)
                .frame(width: 900, height: 600))
        hosting.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let well = TerminalColors.ns(TerminalTheme.graphite.colors.background).usingColorSpace(.sRGB)!
        // The bar sits along the bottom: there, many pixels aren't the well's colour; in the middle, none are.
        func notWell(_ ys: StrideTo<Int>) -> Int {
            var count = 0
            for y in ys {
                for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if abs(c.redComponent - well.redComponent) + abs(c.greenComponent - well.greenComponent) > 0.08 {
                        count += 1
                    }
                }
            }
            return count
        }
        let h = rep.pixelsHigh
        #expect(notWell(stride(from: h - h / 8, to: h - 8, by: 4)) > 200)
        #expect(notWell(stride(from: h / 3, to: h / 2, by: 8)) < 20)
    }
}

/// The terminal a reused well shows.
@MainActor @Observable
private final class Shown {
    var item: TerminalItem
    init(_ item: TerminalItem) { self.item = item }
}

/// One well whose terminal changes, as the open view's does.
private struct SwitchedWell: View {
    let shown: Shown
    var body: some View { TerminalWell(item: shown.item) }
}
