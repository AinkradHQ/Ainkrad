import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// A project's own settings and note: their words, and pictures of Project Settings and the start page's values at
/// 470, 900 and 1400, night and day, written as PNGs to the `AINKRAD_SHOTS` folder (without it that test is skipped).
@MainActor
struct ProjectSettingsShotsTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]
    private static let height: CGFloat = 1100
    private let at = Date()

    private var project: Project {
        Project(
            id: "p", name: "Harbor", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at,
            repos: [
                .init(
                    id: "r0", name: "harbor-web", repoUrl: "https://github.com/example-org/harbor-web",
                    defaultBranch: "main", position: 0, base: "development"),
                .init(
                    id: "r1", name: "harbor-api", repoUrl: "https://github.com/example-org/harbor-api",
                    defaultBranch: "main", position: 1, baseBranch: "main", base: "main"),
            ], baseBranch: "development", branchPrefix: "harbor/", prDraft: true, base: "development")
    }

    private var note: BrainMemory {
        BrainMemory(
            id: "n", kind: .procedure,
            body: "Web and API ship together.\nName branches type/area-slug.\nRun pnpm test before you call it done.",
            projectId: "p", via: .app, given: 0, confirmed: 0, createdAt: at, updatedAt: at, note: true)
    }

    @Test func aRepoSaysItsBaseAndWhereItComesFrom() {
        let repos = project.repoList
        #expect(ProjectHow.base(of: repos[0], in: project) == "base development (project’s)")
        #expect(ProjectHow.base(of: repos[1], in: project) == "base main (its own)")
    }

    @Test func theProjectsOwnChoicesWinOverSettings() {
        let defaults = Scratch().defaults
        defaults.set("me/", forKey: Prefs.branchPrefix.key)
        var plain = project
        (plain.branchPrefix, plain.prDraft, plain.baseBranch) = (nil, nil, nil)
        #expect(ProjectHow.prefix(of: plain, defaults) == "me/")
        #expect(ProjectHow.drafts(of: plain, defaults))
        #expect(!ProjectHow.hasOwn(plain))
        plain.branchPrefix = ""
        plain.prDraft = false
        #expect(ProjectHow.prefix(of: plain, defaults).isEmpty)
        #expect(!ProjectHow.drafts(of: plain, defaults))
        #expect(ProjectHow.hasOwn(plain))
    }

    @Test func theWordsSayThePrefixIsToldNotEnforced() {
        #expect(ProjectHow.prefixHelp("harbor/").hasPrefix("Sessions are told to start new branch names"))
        #expect(SessionStartValues.branches("") == "Branches named as the repo does")
        #expect(SessionStartValues.branches("harbor/") == "New branches start harbor/")
        #expect(SessionStartValues.drafts(false) == "Pull requests open ready")
        #expect(ProjectHow.words(in: "Run the\ntests  first.") == 4)
    }

    @Test func theStartPageListsEachReposBaseWhenTheyDiffer() {
        let repos = project.repoList
        #expect(StartChoice.baseTitle(repos) == "harbor-web development, harbor-api main")
        #expect(StartChoice.baseTitle([repos[0]]) == "development")
        #expect(StartChoice.baseTitle([]) == "the default branch")
    }

    @Test func aReposDefaultAndBaseAreBothHeld() {
        #expect(project.heldBranches(of: "harbor-web") == ["main", "development"])
        #expect(project.heldBranches(of: "harbor-api") == ["main"])
    }

    @Test func aFieldSendsAnEditOnceAndKeepsNewerTyping() {
        var field = SavedField()
        field.load("me/")
        #expect(field.text == "me/")
        #expect(field.take(unless: Prefs.prefixProblem) == nil)
        field.text = "a b"
        #expect(field.take(unless: Prefs.prefixProblem) == nil)
        field.text = " harbor/ "
        #expect(field.take(unless: Prefs.prefixProblem) == "harbor/")
        #expect(field.take(unless: Prefs.prefixProblem) == nil)
        field.text = "harbor-2/"
        field.load("harbor/")
        #expect(field.text == "harbor-2/")
        #expect(field.take(unless: Prefs.prefixProblem) == "harbor-2/")
        field.load("harbor-2/")
        field.text = ""
        #expect(field.take(unless: Prefs.prefixProblem) == "")
        // An answer for an older edit never replaces the newer one, and Return sends a failed save again.
        field = SavedField()
        field.text = "a"
        _ = field.take(unless: Prefs.branchProblem)
        field.text = "ab"
        _ = field.take(unless: Prefs.branchProblem)
        field.load("a")
        #expect(field.text == "ab")
        #expect(field.take(unless: Prefs.branchProblem) == nil)
        #expect(field.take(again: true, unless: Prefs.branchProblem) == "ab")
    }

    @Test func savingTheNoteAddsChangesDeletesOrLeavesIt() {
        #expect(ProjectHow.noteSave("", over: nil) == .keep)
        #expect(ProjectHow.noteSave("Ship together.", over: nil) == .add)
        #expect(ProjectHow.noteSave("Ship together.", over: "Ship together.") == .keep)
        #expect(ProjectHow.noteSave("Ship apart.", over: "Ship together.") == .change)
        #expect(ProjectHow.noteSave("", over: "Ship together.") == .delete)
    }

    private func draw(width: CGFloat, night: Bool) async throws {
        let stores = CoreStores()
        stores.projects.load([project])
        stores.memories.load([note])
        // Over the wallpaper, as in the app: glass over nothing draws as a blank slab.
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            VStack(spacing: Space.s4) {
                ProjectSettingsPage(project: project)
                SessionStartValues(project: project).frame(maxWidth: 640)
            }
            .padding(Space.s4)
        }
        .environment(ProjectsModel(stores: stores) { nil })
        .environment(SessionsModel(stores: stores, defaults: Scratch().defaults, remembers: false) { nil })
        .environment(ShellModel(defaults: Scratch().defaults))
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
                path: "project-settings-\(Int(width))-\(night ? "night" : "day").png"))
    }

    @Test(.enabled(if: folder != nil)) func projectSettingsDrawsAtEachWidth() async throws {
        for night in [true, false] {
            for width: CGFloat in [470, 900, 1400] {
                try await draw(width: width, night: night)
            }
        }
    }
}
