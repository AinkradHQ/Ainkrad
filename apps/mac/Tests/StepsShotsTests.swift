import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Pictures of the steps card: a finished run folded to its line, the run still at work open, and a finished run
/// with a failed step in sight. At 470, 900 and 1400, night and day, over the wallpaper, written as PNGs to the
/// `AINKRAD_SHOTS` folder. Without it the test is skipped.
@MainActor
struct StepsShotsTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]
    private static let height: CGFloat = 520

    private func card(_ calls: [(String, String, String)], live: Bool) throws -> StepsCard {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let rows = try calls.enumerated().map { index, call in
            let (title, kind, status) = call
            let input = kind == "execute" ? #","rawInput":{"command":"\#(title)"}"# : ""
            let path = kind == "execute" ? "" : #","locations":[{"path":"\#(title.split(separator: " ")[1])"}]"#
            let data =
                #"{"sessionUpdate":"tool_call","toolCallId":"t\#(index)","title":"\#(title)","kind":"\#(kind)","status":"\#(status)"\#(input)\#(path)}"#
            let row = #"{"seq":\#(index + 1),"at":"2027-01-02T10:00:\#(10 + index * 9)Z","kind":"acp","data":\#(data)}"#
            return try decoder.decode(SessionUpdateRow.self, from: Data(row.utf8))
        }
        let blocks = ThreadBlock.blocks(SessionTimeline(rows: rows).items)
        guard case .steps(_, let work, let span, let waited) = blocks.first else {
            throw CocoaError(.coderInvalidValue)
        }
        return StepsCard(rows: work, span: span, waited: waited, live: live, waitingForYou: false)
    }

    private func runs() throws -> some View {
        let finished = [
            ("Read src/auth/login.ts", "read", "completed"), ("Read src/auth/session.ts", "read", "completed"),
            ("rg -n Set-Cookie src", "execute", "completed"), ("Edit src/auth/login.ts", "edit", "completed"),
            ("pnpm test --filter auth", "execute", "completed"),
        ]
        let working = [
            ("Read src/auth/login.ts", "read", "completed"), ("git status --short", "execute", "completed"),
            ("pnpm test --filter auth", "execute", "in_progress"),
        ]
        let failed = [
            ("Edit scripts/release.sh", "edit", "completed"),
            ("bash scripts/release.sh --dry-run", "execute", "failed"),
            ("bash scripts/release.sh --dry-run", "execute", "completed"),
        ]
        let cards = (
            try card(finished, live: false), try card(working, live: true), try card(failed, live: false)
        )
        return VStack(alignment: .leading, spacing: Space.s4) {
            cards.0
            cards.1
            cards.2
        }
        .padding(Space.s4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func draw(width: CGFloat, night: Bool) async throws {
        // Over the wallpaper, as in the app: glass over nothing draws as a blank slab.
        let cards = try runs()
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            cards
        }
        .coreTheme()
        .frame(width: width, height: Self.height)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: Self.height), styleMask: [.borderless],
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
            to: URL(fileURLWithPath: folder).appending(path: "steps-\(Int(width))-\(night ? "night" : "day").png"))
    }

    @Test(.enabled(if: folder != nil)) func theRunsDrawAtEachWidth() async throws {
        for night in [true, false] {
            for width: CGFloat in [470, 900, 1400] { try await draw(width: width, night: night) }
        }
    }
}
