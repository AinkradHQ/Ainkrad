import AinkradKit
import AinkradUI
import Foundation
import Observation
import SwiftUI

/// General → Backups: Core's daily database backups, the last one, Back Up Now, and why the last run failed. The
/// backups live on the Core box; this only shows their names, sizes and times (`/core/backups`).
@MainActor @Observable
final class BackupsModel {
    enum Phase: Equatable { case idle, running, done, failed }

    /// What Core said; nil before the first answer.
    private(set) var backups: CoreBackups?
    private(set) var loadFailed = false
    private(set) var phase = Phase.idle
    @ObservationIgnored private let list: @MainActor () async throws(CoreError) -> CoreBackups?
    @ObservationIgnored private let backUp: @MainActor () async throws(CoreError) -> Void
    @ObservationIgnored private let toast: @MainActor (ToastItem) -> Void
    @ObservationIgnored private var settle: Task<Void, Never>?

    /// `list` answers nil when there is no Core to ask.
    init(
        list: @escaping @MainActor () async throws(CoreError) -> CoreBackups?,
        backUp: @escaping @MainActor () async throws(CoreError) -> Void,
        toast: @escaping @MainActor (ToastItem) -> Void = { _ in }
    ) {
        self.list = list
        self.backUp = backUp
        self.toast = toast
    }

    convenience init(context: SettingsContext) {
        self.init(
            list: { () throws(CoreError) in try await context.core?.coreBackups() },
            backUp: { () throws(CoreError) in
                guard let core = context.core else { throw .unreachable }
                try await core.backUpCore()
            },
            toast: { context.toast($0) })
    }

    var connected: Bool { backups != nil }
    /// The newest backup, daily or Back Up Now; a restore's safety copy isn't one the owner made.
    var newest: CoreBackup? { backups?.backups.first { !$0.name.hasPrefix("before-restore-") } }
    /// The last run, when it failed.
    var failure: BackupRun? { backups?.last.flatMap { $0.ok ? nil : $0 } }

    func load() async {
        do throws(CoreError) {
            backups = try await list()
            loadFailed = false
        } catch {
            loadFailed = true
        }
    }

    /// Back Up Now: runs one on Core, then reloads the list; "Backed Up" shows a moment. A failure's reason is the
    /// last run Core keeps, shown in its warning row; when Core couldn't say (unreachable), a toast says it.
    func backUpNow() async {
        guard phase != .running else { return }
        settle?.cancel()
        phase = .running
        do throws(CoreError) {
            try await backUp()
            phase = .done
        } catch {
            phase = .failed
            await load()
            if failure == nil { toast(ToastItem("Unable to back up. \(error.line)", kind: .error)) }
            return
        }
        await load()
        settle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, self?.phase == .done else { return }
            self?.phase = .idle
        }
    }
}

/// The Backups card under This Core.
struct BackupsSection: View {
    let model: BackupsModel
    var index = 1
    var now = Date.now
    @Environment(\.corePalette) private var palette

    var body: some View {
        GlassSection(
            "Backups", sub: "A copy of Core's database, made every day", symbol: "externaldrive", hue: .accent,
            index: index
        ) {
            VStack(alignment: .leading, spacing: 0) {
                CoreSettingLine("Last backup", sub: lastLine, symbol: "clock.arrow.circlepath") {
                    Button {
                        Task { await model.backUpNow() }
                    } label: {
                        switch model.phase {
                        case .done: Label("Backed Up", systemImage: "checkmark")
                        case .running: Text("Backing Up…")
                        case .idle, .failed: Text("Back Up Now")
                        }
                    }
                    .buttonStyle(CoreButtonStyle(.secondary, busy: model.phase == .running))
                    .disabled(!model.connected)
                    .help("Make a backup of Core's database now")
                }
                if let failure = model.failure {
                    CoreSettingLine(
                        "Couldn't back up", sub: failure.error ?? "Core didn't say why.",
                        symbol: "exclamationmark.triangle"
                    ) {
                        CoreStatusLine(RelativeAge.ago(failure.at, now: now), color: palette.tone(.critical))
                            .coreFont(size: MacTextSize.detail, weight: .medium)
                            .foregroundStyle(GlassInk.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let backups = model.backups {
                    SettingsFoot(symbol: "folder", text: Self.keptLine(backups))
                }
            }
            .coreAnimation(Motion.out(Motion.ui), value: model.failure?.at)
        }
        .task { await model.load() }
    }

    private var lastLine: String {
        if model.loadFailed { return "Unable to load from Core. It loads again when this page opens." }
        guard let backups = model.backups else { return "Connect to a Core to see its backups." }
        guard let newest = model.newest else {
            return backups.hour < 24
                ? "None yet. The first is made at \(Self.clock(utcHour: backups.hour))." : "None yet."
        }
        let size = ByteCountFormatter.string(fromByteCount: newest.size, countStyle: .file)
        return "\(RelativeAge.ago(newest.createdAt, now: now)) · \(size)"
    }

    /// "Kept on the Core box in /srv/…: one a day for 7 days at 04:00, and the last 3 made with Back Up Now."
    static func keptLine(_ backups: CoreBackups) -> String {
        let daily =
            backups.hour < 24
            ? "one a day for \(backups.keep) days at \(clock(utcHour: backups.hour))"
            : "no daily backup"
        return
            "Kept on the Core box in \(backups.folder): \(daily), and the last \(backups.manualKeep) made with Back Up Now."
    }

    /// Core's backup hour (UTC) on this Mac's clock.
    static func clock(utcHour: Int, calendar: Calendar = .current) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let at = utc.date(bySettingHour: utcHour, minute: 0, second: 0, of: .now) ?? .now
        return at.formatted(Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar))
    }
}
