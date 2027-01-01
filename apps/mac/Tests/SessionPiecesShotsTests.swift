import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Pictures of the small session pieces that have no screen test of their own: the note on a session that works long,
/// what an agent without modes says in place of a mode menu, and a filled island's list where it goes on. At 640, 900
/// and 1400, night and day, over the wallpaper, written as PNGs to the `AINKRAD_SHOTS` folder. Without it the test is
/// skipped.
@MainActor
struct SessionPiecesShotsTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]

    private var working: Session {
        let now = Date()
        return Session(
            id: "s1", projectId: "p", runnerId: "m1", agent: "opencode", title: "Tidy the deploy scripts",
            state: .working, branch: "b", branches: [], mode: nil, pendingAsk: nil,
            usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: now,
            updatedAt: now)
    }

    private var pieces: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            SessionGuardNotice(note: "It has worked for 45 min without a pause.", session: working)
            HStack(spacing: Space.s2) {
                AskingLabel(asks: true)
                AskingLabel(asks: false)
                AskingLabel(asks: false, compact: true)
            }
            CoreIsland("Repos", symbol: "shippingbox", count: 14, fill: true) {
                ForEach(1...14, id: \.self) { number in
                    Text("northwind/service-\(number)").coreFont(size: MacTextSize.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.s2).padding(.vertical, Space.s2)
                }
            }
            .frame(height: 260)
        }
        .padding(Space.s4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func draw(_ name: String, width: CGFloat, night: Bool) async throws {
        // Over the wallpaper, as in the app: glass over nothing draws as a blank slab.
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            pieces
        }
        .environment(SessionsModel(stores: CoreStores(), defaults: Scratch().defaults, remembers: false) { nil })
        .coreTheme()
        .frame(width: width, height: 520)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 520), styleMask: [.borderless],
            backing: .buffered, defer: false)
        // Closed by the test, released by Swift: AppKit must not release it too.
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(800))
        guard let folder = Self.folder, let png = try await WindowShot.png(host) else { return }
        try png.write(
            to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(Int(width))-\(night ? "night" : "day").png"))
    }

    @Test(.enabled(if: folder != nil)) func thePiecesDrawAtEachWidth() async throws {
        for night in [true, false] {
            for width: CGFloat in [640, 900, 1400] {
                try await draw("session-pieces", width: width, night: night)
            }
        }
    }
}
