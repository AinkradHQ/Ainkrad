import AinkradKit
import AinkradUI
import AppKit
import Foundation
import Network
import Observation
import SwiftUI
import Testing

@testable import AinkradMac

/// The live path end to end, short of Core: a real model and well in a window, attached through the real opener to a
/// local WebSocket server that sends what Core sends. The screen the window shows must hold the replay.
@MainActor
struct TerminalLiveTests {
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
}

extension TerminalLiveTests {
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

    /// The open terminal's header is one line, in Night and Day; pictures of both go to /tmp for a look.
    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func theHeaderIsOneQuietLine(appearance: NSAppearance.Name) throws {
        let scratch = Scratch()
        let stores = CoreStores()
        let now = Date.now
        stores.runners.load([
            Runner(
                id: "m1", name: "studio-mac", platform: "macos-arm64", online: true, agents: [], version: "1",
                lastSeenAt: now)
        ])
        stores.terminals.load([
            Terminal(
                id: "A", runnerId: "m1", folder: .init(kind: .home), title: "dev@studio-mac:~", state: .running,
                createdAt: now, updatedAt: now),
            Terminal(
                id: "B", runnerId: "m1", folder: .init(kind: .home), title: "migrate", state: .ended, reason: .exited,
                exitCode: 1, createdAt: now, updatedAt: now),
        ])
        let model = TerminalsModel(stores: stores, defaults: scratch.defaults) { nil }
        let shell = ShellModel(defaults: scratch.defaults)
        let background = appearance == .darkAqua ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)
        let view = NSHostingView(
            rootView: VStack(spacing: 0) {
                TerminalHeader(item: model.item("A")!, width: .wide)
                TerminalHeader(item: model.item("B")!, width: .wide)
                TerminalHeader(item: model.item("A")!, width: .narrow)
            }
            .padding(Space.s3).frame(width: 900).background(Color(nsColor: background))
            .environment(model).environment(shell))
        view.appearance = NSAppearance(named: appearance)
        view.frame = CGRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        // Three one-line headers, each its height and its gap below, and the padding.
        let oneLine = TerminalMetrics.header + Space.s2
        #expect(view.fittingSize.height <= oneLine * 3 + Space.s3 * 2 + 1)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let name = appearance == .darkAqua ? "night" : "day"
        try rep.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: "/tmp/ainkrad-terminal-header-\(name).png"))
    }

    /// The list with 1, 3 and 12 terminals and an ended terminal's well, in Night and Day: pictures to /tmp for a look.
    /// The key hints sit whole under the rows, and stay when 12 rows scroll.
    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua], [1, 3, 12])
    func theListAndTheWellAreBuiltFromTheSharedParts(appearance: NSAppearance.Name, rows: Int) async throws {
        let scratch = Scratch()
        let stores = CoreStores()
        let now = Date.now
        stores.runners.load([
            Runner(
                id: "m1", name: "studio-mac", platform: "macos-arm64", online: true, agents: [], version: "1",
                lastSeenAt: now),
            Runner(
                id: "m2", name: "build-box", platform: "linux-x86_64", online: false, agents: [], version: "1",
                lastSeenAt: now.addingTimeInterval(-2400)),
        ])
        let lines = [
            "Tests  54 passed (54) · Duration 1.84s", "10:39:02 [vite] hmr update /src/checkout/Summary.tsx",
            "bench 3 of 8: checkout p95 182ms",
        ]
        var terminals = (0..<rows).map { n in
            Terminal(
                id: "t\(n)", runnerId: n == 2 ? "m2" : "m1", folder: .init(kind: .home), title: "terminal \(n + 1)",
                state: n == 2 ? .machineOffline : .running, lastLine: lines[n % lines.count],
                createdAt: now.addingTimeInterval(Double(-600 - n)), updatedAt: now)
        }
        terminals.append(
            Terminal(
                id: "e", runnerId: "m1", folder: .init(kind: .home), title: "migrate", state: .ended,
                lastLine: "error: relation already exists", reason: .exited, exitCode: 1, createdAt: now,
                updatedAt: now))
        stores.terminals.load(terminals)
        let model = TerminalsModel(stores: stores, defaults: scratch.defaults) { nil }
        model.selection = "t0"
        let shell = ShellModel(defaults: scratch.defaults)
        let background = appearance == .darkAqua ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)
        @FocusState var find: Bool
        let size = CGSize(width: 1200, height: 720)
        let view = NSHostingView(
            rootView: VStack(spacing: Space.s3) {
                TerminalListView(width: .wide, findFocused: $find)
                TerminalWell(item: model.item("e")!).frame(height: 140)
            }
            .padding(Space.s3).frame(width: size.width, height: size.height).background(Color(nsColor: background))
            .environment(model).environment(shell).coreTheme())
        view.appearance = NSAppearance(named: appearance)
        // In a window (off screen), so the rows rise in as they do in the app.
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let name = appearance == .darkAqua ? "night" : "day"
        try rep.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: "/tmp/ainkrad-terminals-\(name)-\(rows).png"))
        // The header alone: Find and the New Terminal split button.
        if rows == 3,
            let header = rep.cgImage?.cropping(
                to: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh / 6))
        {
            try NSBitmapImageRep(cgImage: header).representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: "/tmp/ainkrad-split-button-\(name).png"))
        }
        // Ended terminals aren't listed.
        #expect(!model.order.contains { $0.id == "e" } && model.order.count == rows)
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
            rootView: TerminalWell(item: item).environment(model).environment(ShellModel(defaults: scratch.defaults))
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

/// A one-connection WebSocket server that sends its frames, then stays quiet (no automatic pong, as Core).
final class FrameServer: @unchecked Sendable {
    // @unchecked: the stored properties are `let`s; what the app sent is kept behind `lock`.
    private let listener: NWListener
    private let frames: [TerminalMessage]
    private let queue = DispatchQueue(label: "frame-server")
    private let lock = NSLock()
    private var got: [TerminalMessage] = []

    /// What the app sent, in order.
    var received: [TerminalMessage] { lock.withLock { got } }

    init(frames: [TerminalMessage]) throws {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = false
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: parameters, on: .any)
        self.frames = frames
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            receive(connection)
            send(frames, on: connection)
        }
        return try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: done.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error): done.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [self] data, context, _, error in
            let ws =
                context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if let data, let ws {
                let message: TerminalMessage? =
                    switch ws.opcode {
                    case .binary: .binary(data)
                    case .text: .text(String(decoding: data, as: UTF8.self))
                    default: nil
                    }
                if let message { lock.withLock { got.append(message) } }
            }
            if error == nil { receive(connection) }
        }
    }

    private func send(_ frames: [TerminalMessage], on connection: NWConnection) {
        guard let frame = frames.first else { return }
        let (data, opcode): (Data, NWProtocolWebSocket.Opcode) =
            switch frame {
            case .binary(let data): (data, .binary)
            case .text(let text): (Data(text.utf8), .text)
            }
        let context = NWConnection.ContentContext(
            identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
        connection.send(
            content: data, contentContext: context, isComplete: true,
            completion: .contentProcessed { [self] _ in send(Array(frames.dropFirst()), on: connection) })
    }
}
