import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Pictures of the blocks on tools: a machine's page's, Project Settings' two cards, the notice on a session whose
/// machine lacks one, and a held start's options. At 470, 900 and 1400, night and day, over the wallpaper, written as
/// PNGs to the `AINKRAD_SHOTS` folder. Without it the test is skipped.
@MainActor
struct MachineToolsShotsTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]
    private static let height: CGFloat = 900
    private let at = Date()

    private var project: Project {
        Project(
            id: "p", name: "Lanterna", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at,
            repos: ["lanterna-api", "lanterna-web"].enumerated().map {
                .init(
                    id: "r\($0.offset)", name: $0.element, repoUrl: "https://github.com/northwind/\($0.element)",
                    defaultBranch: "main", position: $0.offset)
            }, needs: ["go", "node", "pnpm", "docker"], needsRead: ["go", "node", "docker"], needsOwn: true)
    }

    private var session: Session {
        Session(
            id: "s1", projectId: "p", runnerId: "lab-mini", agent: "claude", title: "Run the Go gates",
            state: .working, branch: "b", branches: [], mode: nil, pendingAsk: nil,
            usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: at,
            updatedAt: at)
    }

    private func stores() -> CoreStores {
        let machine = { (id: String, platform: String, tools: [String]) in
            Runner(
                id: id, name: id, platform: platform, online: true,
                agents: [.init(id: "claude", name: "Claude Code", ready: true)], tools: tools)
        }
        let stores = CoreStores()
        stores.projects.load([project])
        stores.sessions.load([session])
        stores.runners.load([
            machine("build-box", "linux-x86_64", ["git", "gh", "go", "node", "pnpm", "docker", "make", "python3"]),
            machine("lab-mini", "linux-arm64", ["git", "node", "make", "python3"]),
            machine("studio-mac", "macos-arm64", ["git", "gh", "node", "pnpm", "swift", "make", "cargo"]),
        ])
        return stores
    }

    private var blocks: some View {
        let stores = stores()
        let machine = { (id: String, slots: Int64) in
            Components.Schemas.DecisionCandidate(
                id: id, label: id,
                scores: [
                    .init(name: "has_tools", value: id == "build-box" ? 1 : 0), .init(name: "free_slots", value: slots),
                ])
        }
        let held = CoreDecision(
            id: "d1", at: at, kind: DecisionWords.machine, subject: "s1", level: .suggest, decider: "rules",
            chosen: nil, blocked: nil,
            candidates: [machine("build-box", 1), machine("lab-mini", 3), machine("studio-mac", 2)],
            pick: "build-box", asked: .suggest, open: true, answer: nil, right: nil)
        return ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if let runner = stores.runners["lab-mini"] {
                    MachineNeedsMore(runner: runner)
                    MachineToolsSections(runner: runner).frame(width: MapSize.panel)
                }
                ProjectNeedsSections(project: project)
                SessionToolsNotice(session: session)
                HeldCard(decision: held, title: session.title)
            }
            .padding(Space.s4)
        }
        .environment(MachinesModel(stores: stores) { nil })
        .environment(ProjectsModel(stores: stores) { nil })
        .environment(SessionsModel(stores: stores, defaults: Scratch().defaults, remembers: false) { nil })
        .environment(DecisionsModel(stores: stores) { nil })
        .environment(ShellModel(defaults: Scratch().defaults))
    }

    private func draw(width: CGFloat, night: Bool) async throws {
        // Over the wallpaper, as in the app: glass over nothing draws as a blank slab.
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            blocks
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
            to: URL(fileURLWithPath: folder).appending(
                path: "machine-tools-\(Int(width))-\(night ? "night" : "day").png"))
    }

    @Test(.enabled(if: folder != nil)) func theToolBlocksDrawAtEachWidth() async throws {
        for night in [true, false] {
            for width: CGFloat in [470, 900, 1400] {
                try await draw(width: width, night: night)
            }
        }
    }
}
