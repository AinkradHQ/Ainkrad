import Foundation
import Observation

/// The threads of the sessions someone has opened, kept live. Opening one loads its history from REST page by page;
/// `session.update` events add to every thread already open. The timeline puts rows in seq order and drops repeats, so
/// a live row that races its history page lands in the right place.
@MainActor @Observable
public final class SessionHistories {
    /// Each opened session's thread, by session id.
    public private(set) var timelines: [String: SessionTimeline] = [:]
    /// Sessions whose history has finished loading.
    public private(set) var loaded: Set<String> = []

    public init() {}

    public subscript(id: String) -> SessionTimeline? { timelines[id] }

    /// Loads a session's history, unless it is loaded already. Live rows that arrive meanwhile are kept: the history
    /// folds apart, in order, and each page shows with those rows on top.
    public func open(_ id: String, using connection: CoreConnection) async throws(CoreError) {
        guard !loaded.contains(id) else { return }
        if timelines[id] == nil { timelines[id] = SessionTimeline() }
        var history = SessionTimeline()
        var after = 0
        while true {
            let from = after
            let page = try await connection.call {
                try await $0.listSessionUpdates(path: .init(id: id), query: .init(after: from)).ok.body.json
            }
            for row in page.updates {
                // A row this build can't read at all is skipped; the timeline already tolerates unknown kinds.
                if let row = try? SessionUpdateRow(row) { history.apply(row) }
            }
            timelines[id] = history.adding(liveFrom: timelines[id] ?? SessionTimeline())
            guard let next = page.next else { break }
            after = next
        }
        loaded.insert(id)
    }

    /// Adds a `session.update` row to its thread, if that thread is open.
    public func apply(_ event: Event) {
        guard event.kind == "session.update", timelines[event.subject] != nil,
            let row = try? event.data(as: SessionUpdateRow.self)
        else { return }
        timelines[event.subject]?.apply(row)
    }

    /// Fills a thread without Core: tests and screenshot previews.
    public func load(_ id: String, rows: [SessionUpdateRow]) {
        timelines[id] = SessionTimeline(rows: rows)
        loaded.insert(id)
    }

    /// Forgets every thread, so each loads again when next opened (after a `.resync`).
    public func reset() {
        timelines = [:]
        loaded = []
    }
}
