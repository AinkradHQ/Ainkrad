import AinkradKit
import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// Settings → AI Sessions → Always allowed: the person's rules, Remove and its Undo; pictures of the card with rules
/// and without, night and day, written to `AINKRAD_SHOTS` when it is set.
@MainActor
struct PermissionRulesTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]
    static let saved = Date(timeIntervalSince1970: 1_798_800_000)  // 2027-01-01

    static func rule(_ id: String, _ kind: String, used: Int = 0, session: String? = nil) -> PermissionRule {
        PermissionRule(id: id, projectId: "p1", kind: kind, sessionId: session, used: used, createdAt: saved)
    }

    /// A model over a scripted Core that keeps the rules it is given.
    final class FakeCore {
        var rules: [PermissionRule]
        var fail: CoreError?
        var toasts: [ToastItem] = []
        init(_ rules: [PermissionRule]) { self.rules = rules }

        @MainActor func model() -> PermissionRulesModel {
            PermissionRulesModel(
                list: { () throws(CoreError) in self.rules },
                delete: { id throws(CoreError) in
                    if let fail = self.fail { throw fail }
                    self.rules.removeAll { $0.id == id }
                },
                restore: { rule throws(CoreError) in self.rules.append(rule) },
                toast: { self.toasts.append($0) })
        }
    }

    @Test func removingARuleSaysSoAndUndoPutsItBack() async throws {
        let core = FakeCore([Self.rule("r1", "gh run view --log", used: 12), Self.rule("r2", "cargo test")])
        let model = core.model()
        await model.load()
        await model.remove(model.rules[0])
        #expect(model.rules.map(\.id) == ["r2"] && core.rules.map(\.id) == ["r2"])
        let toast = try #require(core.toasts.last)
        #expect(toast.message == "Removed: gh run view --log asks again")
        guard case .undo(let undo)? = toast.action else {
            Issue.record("The toast offers no Undo")
            return
        }
        undo()
        try await until { model.rules.count == 2 }
        #expect(core.rules.map(\.kind).sorted() == ["cargo test", "gh run view --log"])
    }

    @Test func aRuleCoreCouldNotRemoveStays() async {
        let core = FakeCore([Self.rule("r1", "cargo test")])
        core.fail = .unreachable
        let model = core.model()
        await model.load()
        await model.remove(model.rules[0])
        #expect(model.rules.count == 1 && core.toasts.last?.kind == .error)
    }

    @Test func anotherDevicesChangeLoadsTheRulesAgain() async throws {
        let core = FakeCore([])
        let model = core.model()
        await model.load()
        core.rules = [Self.rule("r1", "cargo test")]
        let event = #"{"seq":1,"at":"2027-01-01T00:00:00Z","kind":"permission_rules.changed","subject":"r1","data":{}}"#
        model.heard(try Event(json: Data(event.utf8)))
        try await until { model.rules.count == 1 }
    }

    private func until(_ done: @MainActor () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }

    // MARK: Pictures

    private func draw(_ rules: [PermissionRule], _ name: String, night: Bool, width: CGFloat) async throws {
        let stores = CoreStores()
        let at = Date(timeIntervalSince1970: 0)
        stores.projects.load([
            Project(id: "p1", name: "Lanterna", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at)
        ])
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            AlwaysAllowedSection(model: FakeCore(rules).model(), stores: stores, index: 0).padding(Space.s6)
        }
        .environment(ShellModel(defaults: Scratch().defaults))
        .coreTheme()
        .frame(width: width, height: 420)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 420), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.contentView = nil
            window.close()
        }
        try await Task.sleep(for: .milliseconds(900))
        guard let folder = Self.folder, let png = try await WindowShot.png(host) else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try png.write(
            to: URL(fileURLWithPath: folder)
                .appending(path: "always-allowed-\(name)-\(Int(width))-\(night ? "night" : "day").png"))
    }

    @Test(.enabled(if: folder != nil)) func theCardWithRulesAndWithout() async throws {
        let rules = [
            Self.rule("r1", "gh run view --log", used: 12), Self.rule("r2", "cargo test", used: 1),
            Self.rule("r3", "pnpm test --filter --reporter"),
        ]
        for night in [true, false] {
            for width: CGFloat in [640, 900] {
                try await draw(rules, "rules", night: night, width: width)
            }
            try await draw([], "none", night: night, width: 900)
        }
    }
}
