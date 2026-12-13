import Foundation

public typealias Session = Components.Schemas.Session
public typealias Project = Components.Schemas.Project
public typealias Runner = Components.Schemas.Runner

extension Session: Identifiable {}
extension Project: Identifiable {}
extension Runner: Identifiable {}

extension LiveStore.Rules where Record == Session {
    /// AI sessions, the most recently changed first.
    public static var sessions: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listSessions().ok.body.json }
            },
            upserts: ["session.created", "session.updated"],
            removes: ["session.deleted"],
            version: \.updatedAt,
            order: { $0.updatedAt > $1.updatedAt }
        )
    }
}

extension LiveStore.Rules where Record == Project {
    /// Projects by name.
    public static var projects: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listProjects().ok.body.json }
            },
            upserts: ["project.created", "project.updated"],
            removes: ["project.deleted"],
            version: \.updatedAt,
            order: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        )
    }
}

extension LiveStore.Rules where Record == Runner {
    /// Machines by name.
    public static var runners: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listRunners().ok.body.json }
            },
            upserts: ["runner.online", "runner.offline"],
            // A machine is a device: removing it revokes that device, same id.
            removes: ["device.revoked"],
            // A machine never seen yet has no time; any event about it is newer.
            version: { $0.lastSeenAt ?? .distantPast },
            order: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        )
    }
}

/// Core's live records for one connection: what every screen lists. Load once, then feed it the event stream; a
/// `.resync` reloads everything.
@MainActor
public final class CoreStores {
    public let sessions = LiveStore(.sessions)
    public let projects = LiveStore(.projects)
    public let runners = LiveStore(.runners)
    /// The threads of the sessions opened so far.
    public let histories = SessionHistories()
    /// Whether the live link to Core is up: nil before it first tries, false while it retries.
    public private(set) var reachable: Bool?

    /// Hears every event after the stores took it, for the few that no store keeps (`github.logged_in`).
    public var onEvent: (@MainActor (Event) -> Void)?

    public init() {}

    /// Loads every store from REST, side by side; the first failure is thrown.
    public func reload(using connection: CoreConnection) async throws(CoreError) {
        async let s: Void = sessions.reload(using: connection)
        async let p: Void = projects.reload(using: connection)
        async let r: Void = runners.reload(using: connection)
        do {
            _ = try await (s, p, r)
        } catch {
            throw error as? CoreError ?? .unexpected(status: nil)
        }
    }

    /// Hands one event to the store it belongs to.
    public func apply(_ event: Event) {
        sessions.apply(event)
        projects.apply(event)
        runners.apply(event)
        histories.apply(event)
        onEvent?(event)
    }

    /// Follows Core until cancelled: loads, then applies every event, reloading after a `.resync`. A failed load is
    /// retried at the next event, so a Core that comes back fills the lists. Throws only when the token was revoked.
    public func follow(_ connection: CoreConnection) async throws(CoreError) {
        defer { reachable = nil }
        // The stream and the first load start together, and versions decide between them, so their order doesn't
        // matter. ponytail: an event Core sends after the REST snapshot but before the stream is open is missed until
        // that record changes again; close it with a "newest seq" from Core to resume the stream from, if it shows.
        let first = Task { (try? await self.reload(using: connection)) != nil }
        defer { first.cancel() }
        // nil while the first load runs; false after a failed load or a `.resync`, until a reload succeeds.
        var loaded: Bool?
        for try await message in connection.events() {
            switch message {
            case .resync:
                loaded = false
                histories.reset()
            case .event(let event): apply(event)
            case .link(let up): reachable = up
            }
            if loaded == nil { loaded = await first.value }
            if loaded == false { loaded = (try? await reload(using: connection)) != nil }
        }
    }
}
