import Foundation
import Observation
import OpenAPIRuntime

public typealias Terminal = Components.Schemas.Terminal
extension Terminal: Identifiable {}

extension LiveStore.Rules where Record == Terminal {
    /// Terminals, oldest first (so a list's ⌘1…⌘9 stay put). Events never carry `last_line`: see `TerminalLines`.
    public static var terminals: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listTerminals().ok.body.json }
            },
            upserts: ["terminal.created", "terminal.updated", "terminal.exited"],
            removes: ["terminal.deleted"],
            version: \.updatedAt,
            order: { $0.createdAt < $1.createdAt }
        )
    }
}

/// Each terminal's live state (`GET /terminals/lines`): its last printed line (the list's strips) and the title its
/// shell set, shown over a title no one gave. Neither is ever stored on Core, so this holds what the stream said last,
/// and the REST answers' `last_line` until it speaks.
@MainActor @Observable
public final class TerminalLines {
    public private(set) var lines: [String: String] = [:]
    public private(set) var titles: [String: String] = [:]

    public init() {}

    public subscript(id: String) -> String? { lines[id] }

    /// The title the shell set, for a terminal no one renamed.
    public func title(_ id: String) -> String? { titles[id] }

    /// Takes `last_line` from a REST answer for terminals the stream hasn't spoken about yet.
    public func seed(_ terminals: [Terminal]) {
        for terminal in terminals where lines[terminal.id] == nil {
            if let line = terminal.lastLine { lines[terminal.id] = line }
        }
    }

    public func set(_ id: String, _ text: String) {
        if lines[id] != text { lines[id] = text }
    }

    /// Hears each new last line, after it is kept (Terminals follows a job's suspended line with it).
    @ObservationIgnored public var onLine: (@MainActor (_ id: String, _ text: String) -> Void)?

    /// One event: both current values; one left out has none (an absent title went back to the given name).
    public func apply(_ line: Components.Schemas.TerminalLine) {
        if let text = line.text {
            set(line.id, text)
            onLine?(line.id, text)
        }
        if titles[line.id] != line.title { titles[line.id] = line.title }
    }

    /// Follows the stream until cancelled, reconnecting with backoff; each connect starts with every line Core holds.
    public func follow(_ connection: CoreConnection) async {
        let backoff = Backoff()
        var failures = 0
        while !Task.isCancelled {
            do {
                let body = try await connection.call { try await $0.streamTerminalLines().ok.body.textEventStream }
                failures = 0
                for try await message in body.asDecodedServerSentEvents() {
                    guard let data = message.data,
                        let line = try? CoreJSON.decoder().decode(
                            Components.Schemas.TerminalLine.self, from: Data(data.utf8))
                    else { continue }
                    apply(line)
                }
            } catch let error as CoreError where error == .unauthenticated {
                return
            } catch {
                // Dropped: reconnect below.
            }
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: backoff.wait(afterFailures: failures))
            failures += 1
        }
    }
}
