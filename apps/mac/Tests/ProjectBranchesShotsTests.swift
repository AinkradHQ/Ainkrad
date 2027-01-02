import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Pictures of Branches & Pull Requests: as it opens (nothing ticked), and the stale branches with two ticked; at
/// 1400, 1000 (the narrowest with its filters in the header), 900, 640 and a third of a laptop screen (470), night
/// and day, over the wallpaper, written as PNGs to the
/// `AINKRAD_SHOTS` folder. Without it the test is skipped.
@MainActor
struct ProjectBranchesShotsTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]
    private static let height: CGFloat = 560
    /// The project page's rail and its gap.
    private static let rail: CGFloat = 68
    private let now = Date()

    private var project: Project {
        let at = Date(timeIntervalSince1970: 0)
        let names = ["lanterna-api", "lanterna-web", "lanterna-mobile", "lanterna-docs"]
        return Project(
            id: "p1", name: "Lanterna", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at,
            repos: names.enumerated().map {
                .init(
                    id: "r\($0.offset)", name: $0.element, repoUrl: "https://github.com/northwind/\($0.element)",
                    defaultBranch: "main", position: $0.offset)
            })
    }

    /// One repo's facts. `branches`: name, days since its last commit, the commits only it has. `open`: branch, pull
    /// request, its checks. `merged`: branch, pull request.
    private func repo(
        _ name: String, branches: [(String, Double, Int?)], open: [(String, Int, Checks.StatePayload)] = [],
        merged: [(String, Int)] = []
    ) -> RepoFacts {
        let link = { (number: Int) in "https://github.com/northwind/\(name)/pull/\(number)" }
        var facts = RepoFacts(
            repo: name, fetchState: .ok, reason: nil, languages: [], commitsThisMonth: 0, weeklyCommits: [],
            pending: false, lastCommit: nil,
            openPullRequests: open.map {
                .init(
                    number: $0.1, title: "PR \($0.1)", url: link($0.1), branch: $0.0, author: nil, createdAt: now,
                    draft: false, checks: Checks(state: $0.2, since: now.addingTimeInterval(-600)))
            },
            branches: ([("main", 0, nil)] + branches).map {
                .init(name: $0.0, lastCommitAt: now.addingTimeInterval(-$0.1 * 86_400), inSession: false, ahead: $0.2)
            })
        facts.mergedPullRequests = merged.map { .init(number: $0.1, url: link($0.1), branch: $0.0, mergedAt: now) }
        return facts
    }

    private func model() -> ProjectsModel {
        let model = ProjectsModel(stores: CoreStores(), defaults: Scratch().defaults) { nil }
        model.repoFacts["p1"] = ProjectFacts(
            repos: [
                repo(
                    "lanterna-api", branches: [("feat/route-search", 0.2, nil), ("chore/bump-sqlx", 3, 0)],
                    open: [("feat/route-search", 41, .passed)]),
                repo(
                    "lanterna-web",
                    branches: [
                        ("fix/login-redirect", 1, nil), ("wip/onboarding-copy", 6, 4), ("spike/graph-tiles", 63, 3),
                    ],
                    open: [("fix/login-redirect", 40, .failed)]),
                repo(
                    "lanterna-mobile",
                    branches: [("fix/ios-drop-camera-permission", 44, nil), ("feat/offline-maps-cache", 38, nil)],
                    merged: [("fix/ios-drop-camera-permission", 36), ("feat/offline-maps-cache", 35)]),
                repo(
                    "lanterna-docs", branches: [("docs/api-walkthrough", 52, nil)],
                    merged: [("docs/api-walkthrough", 13)]),
            ], fetchedAt: now)
        return model
    }

    private func draw(_ name: String, width: CGFloat, night: Bool, _ model: ProjectsModel) async throws {
        // Over the wallpaper, as in the app: glass over nothing draws as a blank slab.
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            // Beside the rail, as on the project page, so the island is as wide as it is there.
            ProjectBranchesPage(project: project, narrow: width < ProjectLayout.roomy)
                .padding(Space.s4).padding(.leading, Self.rail)
        }
        .environment(model)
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
            to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(Int(width))-\(night ? "night" : "day").png"))
    }

    @Test(.enabled(if: folder != nil)) func thePageDrawsAtEachWidth() async throws {
        for night in [true, false] {
            for width: CGFloat in [470, 640, 900, 1000, 1400] {
                let opening = model()
                #expect(opening.page.picked.isEmpty)
                try await draw("branches-opens", width: width, night: night, opening)
                let ticked = model()
                ticked.page.branchKind = .stale
                ticked.page.picked = [
                    "lanterna-mobile/fix/ios-drop-camera-permission", "lanterna-web/spike/graph-tiles",
                ]
                try await draw("branches-ticked", width: width, night: night, ticked)
            }
        }
    }
}
