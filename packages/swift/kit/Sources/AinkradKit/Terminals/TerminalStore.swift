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

/// What a terminal's processes use and when it last printed, as its row shows them.
public struct TerminalUsage: Equatable, Sendable {
    /// CPU in percent of one core, once its machine said.
    public var cpu: Int?
    /// Memory in use in MB, once its machine said.
    public var memoryMB: Int?
    /// When it last printed, kept only to the half minute: rows say "Active now" or "Quiet for 12 min", and a finer
    /// time would redraw them at every line.
    public var activeAt: Date?

    public init(cpu: Int? = nil, memoryMB: Int? = nil, activeAt: Date? = nil) {
        self.cpu = cpu
        self.memoryMB = memoryMB
        self.activeAt = activeAt
    }
}

/// Each terminal's live state (`GET /terminals/lines`): its last printed line (bells, search, an ended terminal), the
/// title its shell set (shown over a title no one gave), whether a job of its shell is stopped, and what it uses (the
/// rows). None is ever stored on Core, so this holds what the stream said last, and the REST answers' values until it
/// speaks.
@MainActor @Observable
public final class TerminalLines {
    /// How far its last output must move before `TerminalUsage.activeAt` does.
    static let activeStep: TimeInterval = 30

    private(set) var lines: [String: String] = [:]
    private(set) var titles: [String: String] = [:]
    /// Terminals with a stopped job (⌃Z) whose shell has the terminal back: the machine reads real job control.
    private(set) var paused: Set<String> = []
    /// Apart from `lines`, so a row that shows it doesn't redraw at every line.
    private(set) var usages: [String: TerminalUsage] = [:]
    /// Terminals the stream spoke about since it connected: from then on it alone says their live values.
    private var heard: Set<String> = []

    public init() {}

    public subscript(id: String) -> String? { lines[id] }

    /// The title the shell set, for a terminal no one renamed: shown over the stored `title`, which is never one.
    public func title(_ id: String) -> String? { titles[id] }

    /// Whether a job of its shell is stopped.
    public func isPaused(_ id: String) -> Bool { paused.contains(id) }

    /// What it uses and when it last printed, once the stream said.
    public func usage(_ id: String) -> TerminalUsage? { usages[id] }

    /// Takes `last_line`, `shell_title` and `paused` from a REST answer, only for terminals the stream hasn't spoken
    /// about: once it has, a REST value may be stale (a shell title the stream since cleared).
    public func seed(_ terminals: [Terminal]) {
        for terminal in terminals where !heard.contains(terminal.id) {
            if let line = terminal.lastLine { lines[terminal.id] = line }
            if let title = terminal.shellTitle { titles[terminal.id] = title }
            if terminal.paused == true { paused.insert(terminal.id) }
        }
    }

    /// A new stream: what the last one said may be stale (a Core restart forgets shell titles), and each connect
    /// starts with every line Core holds, so the first burst fills it again.
    public func reset() {
        lines = [:]
        titles = [:]
        paused = []
        usages = [:]
        heard = []
    }

    func set(_ id: String, _ text: String) {
        if lines[id] != text { lines[id] = text }
    }

    /// One event: every current value; one left out has none (an absent title went back to the given name).
    public func apply(_ line: Components.Schemas.TerminalLine) {
        heard.insert(line.id)
        if let text = line.text { set(line.id, text) }
        if titles[line.id] != line.shellTitle { titles[line.id] = line.shellTitle }
        let stopped = line.paused ?? false
        if stopped != paused.contains(line.id) {
            if stopped { paused.insert(line.id) } else { paused.remove(line.id) }
        }
        var usage = usages[line.id] ?? TerminalUsage()
        usage.cpu = line.cpu ?? usage.cpu
        usage.memoryMB = line.memoryMb ?? usage.memoryMB
        if let at = line.outputAt, usage.activeAt.map({ at.timeIntervalSince($0) >= Self.activeStep }) ?? true {
            usage.activeAt = at
        }
        if usages[line.id] != usage { usages[line.id] = usage }
    }

    /// Follows the stream until cancelled, reconnecting with backoff; each connect starts with every line Core holds.
    public func follow(_ connection: CoreConnection) async {
        let backoff = Backoff()
        var failures = 0
        while !Task.isCancelled {
            do {
                let body = try await connection.call { try await $0.streamTerminalLines().ok.body.textEventStream }
                failures = 0
                reset()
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
