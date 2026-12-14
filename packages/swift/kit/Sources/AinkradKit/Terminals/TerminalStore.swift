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

/// Each terminal's last printed line, live (`GET /terminals/lines`): the list's strips. Lines are never stored on Core,
/// so this holds what the stream said last, and the REST answers' `last_line` until it speaks.
@MainActor @Observable
public final class TerminalLines {
    public private(set) var lines: [String: String] = [:]

    public init() {}

    public subscript(id: String) -> String? { lines[id] }

    /// Takes `last_line` from a REST answer for terminals the stream hasn't spoken about yet.
    public func seed(_ terminals: [Terminal]) {
        for terminal in terminals where lines[terminal.id] == nil {
            if let line = terminal.lastLine { lines[terminal.id] = line }
        }
    }

    public func set(_ id: String, _ text: String) {
        if lines[id] != text { lines[id] = text }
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
                    set(line.id, line.text)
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
