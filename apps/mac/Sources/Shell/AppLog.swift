import AinkradKit
import Foundation

/// The app's own log, in `~/Library/Logs/Ainkrad/ainkrad.log`: one line per happening worth knowing for a bug report
/// (the Core connecting, machines coming and going, sessions starting and ending, logins changing). Small on purpose:
/// past `maxBytes` it moves to `ainkrad.1.log`, replacing the older one. Every line is redacted first, so a token never
/// reaches the file.
actor AppLog {
    static let shared = AppLog()

    /// Tests (and anything run under XCTest) write to a throwaway folder, never the person's real log.
    static let folder =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        ? URL.temporaryDirectory.appending(path: "AinkradTestLogs", directoryHint: .isDirectory)
        : URL.libraryDirectory.appending(path: "Logs/Ainkrad", directoryHint: .isDirectory)
    static let maxBytes = 256 * 1024

    private let file: URL
    private let maxBytes: Int
    /// Lines on their way, in the order they were noted; the actor writes them one after another.
    private nonisolated let lines: AsyncStream<(String, Date)>.Continuation

    init(folder: URL = AppLog.folder, maxBytes: Int = AppLog.maxBytes) {
        file = folder.appending(path: "ainkrad.log")
        self.maxBytes = maxBytes
        let (stream, lines) = AsyncStream<(String, Date)>.makeStream()
        self.lines = lines
        Task { [weak self] in
            for await (text, date) in stream { await self?.write(text, at: date) }
        }
    }

    /// Adds a line, stamped with the time, after every line noted before it.
    nonisolated static func note(_ text: String) {
        shared.lines.yield((text, .now))
    }

    func write(_ text: String, at date: Date = .now) {
        let line = "\(Self.stamp(date)) \(Self.redact(text))\n"
        let manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? manager.attributesOfItem(atPath: file.path))?[.size] as? Int, size > maxBytes {
            let older = file.deletingLastPathComponent().appending(path: "ainkrad.1.log")
            try? manager.removeItem(at: older)
            try? manager.moveItem(at: file, to: older)
        }
        if !manager.fileExists(atPath: file.path) {
            manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }

    /// The newest `count` lines, oldest first, as (time, words).
    func newest(_ count: Int) -> [(time: String, text: String)] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(count).map { line in
            let parts = line.split(separator: " ", maxSplits: 2)
            guard parts.count == 3 else { return (time: "", text: String(line)) }
            return (time: String(parts[1]), text: String(parts[2]))
        }
    }

    static func stamp(_ date: Date) -> String {
        date.formatted(
            Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)
                .time(includingFractionalSeconds: false).timeSeparator(.colon)
        )
        .replacingOccurrences(of: "T", with: " ")
    }

    /// Takes out anything secret-shaped: device tokens (`ak_app_…`, `ak_run_…`), bearer values, and a URL's user,
    /// password and query.
    static func redact(_ text: String) -> String {
        var out = text
        out = out.replacing(/ak_(app|run)_[A-Za-z0-9_\-]+/, with: "[token]")
        // Provider keys: Anthropic and OpenAI (`sk-ant-…`, `sk-…`), GitHub (`ghp_`, `gho_`, `github_pat_`).
        out = out.replacing(/sk-(ant-)?[A-Za-z0-9_\-]{8,}/, with: "[key]")
        // The App's tokens are longer and hold dots and dashes.
        out = out.replacing(/ghs_[A-Za-z0-9._-]{36,}/, with: "[key]")
        out = out.replacing(/(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{8,}|github_pat_[A-Za-z0-9_]{8,}/, with: "[key]")
        out = out.replacing(/(?i)bearer\s+\S+/, with: "Bearer [token]")
        out = out.replacing(/:\/\/[^\/\s@]+@/, with: "://")
        out = out.replacing(/\?[^\s]*/, with: "")
        return out
    }
}

extension AppLog {
    /// The events worth a line, in words; others are left out.
    nonisolated static func note(_ event: Event) {
        let what: String? =
            switch event.kind {
            case "runner.online": "machine \(event.subject) online"
            case "runner.offline": "machine \(event.subject) offline"
            case "session.created": "session \(event.subject) started"
            case "session.deleted": "session \(event.subject) deleted"
            case "login.updated", "login.deleted", "login.switched": "\(event.kind) \(event.subject)"
            case "github.logged_in", "github.updated", "github.deleted", "github.login_failed":
                "\(event.kind) \(event.subject)"
            case "device.revoked": "device \(event.subject) revoked"
            default: nil
            }
        if let what { note(what) }
    }
}
