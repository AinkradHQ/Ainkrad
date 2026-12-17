import AinkradKit
import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// How the list and the open header lay out, at every width, in Night and Day. Pictures go to /tmp only when asked
/// (`Snapshots`).
@MainActor
struct TerminalLayoutTests: TerminalFixtures {
    /// The open terminal's header is one line, in Night and Day.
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
        guard Snapshots.on else { return }
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try Snapshots.save(rep, as: "terminal-header-\(appearance == .darkAqua ? "night" : "day")")
    }

    /// The open header at 640 and 900: the place shows whole or not at all.
    @Test(.enabled(if: Snapshots.on), arguments: [640, 900])
    func theHeaderNeverClipsThePlace(width: Int) async throws {
        let (model, scratch) = model()
        _ = scratch
        model.stores.terminals.edit("a") { $0.title = "harbor-web deploy" }
        model.open("a", fromList: false)
        let shell = ShellModel(defaults: scratch.defaults)
        let size = CGSize(width: width, height: 80)
        let view = NSHostingView(
            rootView: TerminalHeader(item: model.item("a")!, width: TerminalWidth(CGFloat(width)))
                .padding(Space.s3).frame(width: size.width, height: size.height)
                .background(Color(white: 0.12)).environment(model).environment(shell).coreTheme())
        try Snapshots.save(try await Snapshots.render(view, size: size), as: "terminal-header-\(width)")
    }

    /// The list with 1, 3 and 12 terminals and an ended terminal's well, in Night and Day. The key hints sit whole under
    /// the rows, and stay when 12 rows scroll.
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
        // Ended terminals aren't listed.
        #expect(!model.order.contains { $0.id == "e" } && model.order.count == rows)
        guard Snapshots.on else { return }
        // In a window (off screen), so the rows rise in as they do in the app.
        let rep = try await Snapshots.render(view, size: size, appearance: appearance)
        let name = appearance == .darkAqua ? "night" : "day"
        try Snapshots.save(rep, as: "terminals-\(name)-\(rows)")
        // The header alone: Find and the New Terminal split button.
        if rows == 3,
            let header = rep.cgImage?.cropping(
                to: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh / 6))
        {
            try Snapshots.save(NSBitmapImageRep(cgImage: header), as: "split-button-\(name)")
        }
    }

    /// The list's machine heading and the empty state, as the mockup draws them.
    @Test(.enabled(if: Snapshots.on))
    func theListHeadingAndTheEmptyStateFollowTheMockup() async throws {
        for (name, terminals) in [("list", [terminal("a", age: 30)]), ("empty", [])] {
            let (model, scratch) = model(terminals: terminals)
            let shell = ShellModel(defaults: scratch.defaults)
            @FocusState var find: Bool
            let size = CGSize(width: 1200, height: 520)
            let view = NSHostingView(
                rootView: TerminalListView(width: .wide, findFocused: $find)
                    .padding(Space.s3).frame(width: size.width, height: size.height)
                    .background(Color(white: 0.12)).environment(model).environment(shell).coreTheme())
            try Snapshots.save(try await Snapshots.render(view, size: size), as: "terminals-\(name)")
        }
    }
}
