import Foundation
import Observation

/// One kind of Core record kept up to date: loaded once from REST, then changed by the event stream. Sessions,
/// projects and machines are each one of these, so every list in every app updates the same way.
///
/// Order never matters: the stream may deliver a change before the REST page that predates it, or twice. Each record
/// carries a version (its `updated_at`), and the newer version always wins, so a stale copy can't overwrite a fresh
/// one.
@MainActor @Observable
public final class LiveStore<Record: Identifiable & Decodable & Sendable & Equatable> where Record.ID == String {
    /// Every record, newest version of each, in the order `sort` gives.
    public private(set) var records: [Record] = []
    /// The first load finished: until then an empty list means "nobody knows yet", not "none".
    public private(set) var loaded = false

    @ObservationIgnored private let rules: Rules
    /// Removed ids and when, so a late upsert of a deleted record doesn't bring it back.
    @ObservationIgnored private var removed: [String: Date] = [:]

    public init(_ rules: Rules) { self.rules = rules }

    /// Looks a record up by id.
    public subscript(id: String) -> Record? { records.first { $0.id == id } }

    /// Replaces every record with what Core holds now (the first load, and after a `.resync`), keeping any record the
    /// stream already delivered in a newer version.
    public func reload(using connection: CoreConnection) async throws(CoreError) {
        let fresh = try await rules.load(connection)
        let current = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        records = rules.sorted(
            fresh.filter { !isRemoved($0) }.map { record in
                guard let known = current[record.id], rules.version(known) > rules.version(record) else {
                    return record
                }
                return known
            })
        loaded = true
    }

    /// Replaces every record without asking Core: for tests and screenshot previews that have no Core.
    public func load(_ records: [Record]) {
        self.records = rules.sorted(records)
        loaded = true
    }

    /// Applies one event if its kind belongs to this store; other kinds are ignored. An unreadable payload (a newer
    /// Core's shape) is skipped: one bad event mustn't stop the list from following every later one.
    public func apply(_ event: Event) {
        if rules.upserts.contains(event.kind) {
            guard let record = try? event.data(as: Record.self) else { return }
            upsert(record)
        } else if rules.removes.contains(event.kind) {
            removed[event.subject] = event.at
            records.removeAll { $0.id == event.subject }
        }
    }

    /// Adds a record, or replaces an older version of it. Also for a record an app just made (the POST's answer), so
    /// it shows before its event arrives.
    public func upsert(_ record: Record) {
        guard !isRemoved(record) else { return }
        // Every view that lists these records redraws when `records` is set: an unchanged copy (events repeat) returns
        // before anything is set.
        var next = records
        if let index = next.firstIndex(where: { $0.id == record.id }) {
            guard rules.version(record) >= rules.version(next[index]), next[index] != record else { return }
            next[index] = record
        } else {
            next.append(record)
        }
        records = rules.sorted(next)
    }

    /// Changes a record here at once, for something the app just asked Core to change (a new place in an order), before
    /// Core's answer or event brings the real one; the list is ordered again.
    public func edit(_ id: String, _ change: (inout Record) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        var next = records
        change(&next[index])
        records = rules.sorted(next)
    }

    /// Takes a record out at once, for something the app just deleted, before its event arrives.
    public func remove(_ id: String, at: Date = .now) {
        removed[id] = at
        records.removeAll { $0.id == id }
    }

    private func isRemoved(_ record: Record) -> Bool {
        removed[record.id].map { rules.version(record) <= $0 } ?? false
    }
}

extension LiveStore {
    /// How a store loads, which events change it, how versions compare and how the list is ordered.
    public struct Rules: Sendable {
        let load: @Sendable (CoreConnection) async throws(CoreError) -> [Record]
        let upserts: Set<String>
        let removes: Set<String>
        let version: @Sendable (Record) -> Date
        let order: @Sendable (Record, Record) -> Bool

        public init(
            load: @escaping @Sendable (CoreConnection) async throws(CoreError) -> [Record],
            upserts: Set<String>,
            removes: Set<String> = [],
            version: @escaping @Sendable (Record) -> Date,
            order: @escaping @Sendable (Record, Record) -> Bool
        ) {
            self.load = load
            self.upserts = upserts
            self.removes = removes
            self.version = version
            self.order = order
        }

        func sorted(_ records: [Record]) -> [Record] { records.sorted(by: order) }
    }
}
