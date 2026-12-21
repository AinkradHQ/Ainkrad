import AinkradKit
import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// General → Backups: the last backup and Back Up Now, its states, and why the last run failed; pictures of the card,
/// night and day, written to `AINKRAD_SHOTS` when it is set.
@MainActor
struct BackupsSettingsTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]
    static let now = Date(timeIntervalSince1970: 1_766_242_800)  // 2025-12-20 15:00 UTC

    static func backup(_ hoursAgo: Double, size: Int64 = 482_133) -> CoreBackup {
        CoreBackup(name: "core-\(hoursAgo).dump", size: size, createdAt: now.addingTimeInterval(-hoursAgo * 3600))
    }

    static func backups(_ list: [CoreBackup] = [backup(12)], failed: String? = nil) -> CoreBackups {
        CoreBackups(
            folder: "/opt/ainkrad/storage/backups", keep: 7, manualKeep: 3, hour: 3, backups: list,
            last: failed.map { BackupRun(at: now.addingTimeInterval(-7200), ok: false, error: $0) }
                ?? list.first.map { BackupRun(at: $0.createdAt, ok: true, backup: $0) })
    }

    /// A model over a scripted Core: `answers` is what each list returns, `fail` makes Back Up Now fail.
    final class FakeCore {
        var answers: [CoreBackups?]
        var fail: CoreError?
        /// Back Up Now stays running (a picture of it).
        var hold = false
        var backedUp = 0
        var toasts: [String] = []
        init(_ answers: [CoreBackups?]) { self.answers = answers }

        @MainActor func model() -> BackupsModel {
            BackupsModel(
                list: { () throws(CoreError) in
                    self.answers.count > 1 ? self.answers.removeFirst() : self.answers.first ?? nil
                },
                backUp: { () throws(CoreError) in
                    self.backedUp += 1
                    if self.hold { try? await Task.sleep(for: .seconds(30)) }
                    if let fail = self.fail { throw fail }
                },
                toast: { self.toasts.append($0.message) })
        }
    }

    @Test func backUpNowRunsOnCoreAndShowsTheNewBackup() async {
        let core = FakeCore([Self.backups([Self.backup(30)]), Self.backups([Self.backup(0), Self.backup(30)])])
        let model = core.model()
        await model.load()
        #expect(model.connected && model.newest?.name == "core-30.0.dump" && model.failure == nil)
        await model.backUpNow()
        #expect(core.backedUp == 1 && model.phase == .done && model.newest?.name == "core-0.0.dump")
        #expect(core.toasts.isEmpty)
    }

    @Test func aFailureShowsCoresReasonOrAToastWhenCoreCouldNotSay() async {
        let reason = "pg_dump isn't installed on the Core box. Install the PostgreSQL client tools, or set PG_DUMP."
        let core = FakeCore([Self.backups(), Self.backups(failed: reason)])
        core.fail = .unexpected(status: 500)
        let model = core.model()
        await model.load()
        await model.backUpNow()
        #expect(model.phase == .failed && model.failure?.error == reason && core.toasts.isEmpty)

        let offline = FakeCore([Self.backups()])
        offline.fail = .unreachable
        let quiet = offline.model()
        await quiet.load()
        await quiet.backUpNow()
        #expect(quiet.phase == .failed && quiet.failure == nil)
        #expect(offline.toasts.first?.hasPrefix("Unable to back up.") == true)
    }

    @Test func aSafetyCopyIsNotTheLastBackup() async {
        let safety = CoreBackup(name: "before-restore-1.dump", size: 9, createdAt: Self.now)
        let model = FakeCore([Self.backups([safety, Self.backup(12)])]).model()
        await model.load()
        #expect(model.newest?.name == "core-12.0.dump")
    }

    @Test func withoutACoreNothingCanBeBackedUp() async {
        let model = FakeCore([nil]).model()
        await model.load()
        #expect(!model.connected && !model.loadFailed)
    }

    @Test func theKeptLineNamesTheFolderAndTheCount() {
        let line = BackupsSection.keptLine(Self.backups())
        #expect(line.hasPrefix("Kept on the Core box in /opt/ainkrad/storage/backups: one a day for 7 days at "))
        #expect(line.hasSuffix(", and the last 3 made with Back Up Now."))
    }

    // MARK: Pictures

    private func draw(_ model: BackupsModel, _ name: String, night: Bool, width: CGFloat = 760) async throws {
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            BackupsSection(model: model, index: 0, now: Self.now).padding(Space.s6)
        }
        .environment(ShellModel(defaults: Scratch().defaults))
        .coreTheme()
        .frame(width: width, height: 300)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 300), styleMask: [.borderless],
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
        let png = try #require(try await WindowShot.png(host))
        if let folder = Self.folder {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try png.write(
                to: URL(fileURLWithPath: folder).appending(path: "backups-\(name)-\(night ? "night" : "day").png"))
        }
    }

    @Test(.enabled(if: folder != nil)) func everyStateOfTheCard() async throws {
        let reason = "pg_dump failed (exit status: 1): could not write to file: No space left on device."
        for night in [true, false] {
            let ok = FakeCore([Self.backups()]).model()
            try await draw(ok, "1-last", night: night)
            let running = FakeCore([Self.backups()])
            running.hold = true
            let busy = running.model()
            await busy.load()
            let job = Task { await busy.backUpNow() }
            try await draw(busy, "6-running", night: night)
            job.cancel()
            let failed = FakeCore([Self.backups(failed: reason)]).model()
            try await draw(failed, "2-failed", night: night)
            let none = FakeCore([Self.backups([])]).model()
            try await draw(none, "3-none", night: night)
            let away = FakeCore([nil]).model()
            try await draw(away, "4-no-core", night: night)
            let done = FakeCore([Self.backups()]).model()
            await done.load()
            await done.backUpNow()
            try await draw(done, "5-done", night: night)
        }
    }
}
