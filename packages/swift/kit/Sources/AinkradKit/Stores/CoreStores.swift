import Foundation

public typealias Session = Components.Schemas.Session
public typealias Project = Components.Schemas.Project
public typealias Runner = Components.Schemas.Runner
public typealias Login = Components.Schemas.LoginInfo
public typealias GitHubConnection = Components.Schemas.GitHubConnection
/// A place you SSH into (`Host` alone would be Foundation's).
public typealias CoreHost = Components.Schemas.Host
public typealias SshKey = Components.Schemas.SshKey
/// A choice Core made by itself (`Decision` alone reads as any decision).
public typealias CoreDecision = Components.Schemas.Decision
public typealias DecisionKind = Components.Schemas.DecisionKind
/// How far Core may go by itself: paused, away, and the day's limits for decision models.
public typealias Autonomy = Components.Schemas.Autonomy
/// A decision model in the person's catalog (`Decider` alone reads as whoever decided).
public typealias DecisionModel = Components.Schemas.Decider
/// One sentence the Brain tells AI Sessions before their first prompt.
public typealias BrainMemory = Components.Schemas.Memory
/// A lesson the Brain proposed to keep: what its `brain.keep` decision is about.
public typealias BrainSuggestion = Components.Schemas.Suggestion

extension Session: Identifiable {}
extension Project: Identifiable {}
extension Runner: Identifiable {}
extension Login: Identifiable {}
extension GitHubConnection: Identifiable {}
extension CoreHost: Identifiable {}
extension SshKey: Identifiable {}
extension CoreDecision: Identifiable {}
extension DecisionKind: Identifiable {}
extension DecisionModel: Identifiable {}
extension BrainMemory: Identifiable {}
extension BrainSuggestion: Identifiable {}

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

extension LiveStore.Rules where Record == Login {
    /// The agent accounts Core holds (never their values), by agent, then priority (1 is tried first).
    public static var logins: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listLogins().ok.body.json }
            },
            upserts: ["login.updated"],
            removes: ["login.deleted"],
            version: \.updatedAt,
            order: { ($0.agent, $0.priority) < ($1.agent, $1.priority) }
        )
    }
}

extension LiveStore.Rules where Record == GitHubConnection {
    /// GitHub's connections, in the order Core tries them. A connection has no version: the latest word wins.
    public static var github: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listGithubConnections().ok.body.json }
            },
            upserts: ["github.logged_in", "github.updated"],
            removes: ["github.deleted"],
            version: { _ in .distantPast },
            order: { $0.priority < $1.priority }
        )
    }
}

extension LiveStore.Rules where Record == CoreHost {
    /// Hosts by name.
    public static var hosts: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listHosts().ok.body.json }
            },
            upserts: ["host.created", "host.updated"],
            removes: ["host.deleted"],
            version: \.updatedAt,
            order: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        )
    }
}

extension LiveStore.Rules where Record == CoreDecision {
    /// The newest decisions Core made and every one that still waits for an answer, newest first. An answer changes
    /// a decision without a new time: the latest word wins.
    public static var decisions: Self {
        .init(
            load: { connection throws(CoreError) in
                let newest = try await connection.call {
                    try await $0.listDecisions(query: .init(limit: 200)).ok.body.json
                }
                // An old question still holds its AI Session's start: it must not fall off the end.
                let waiting = try await connection.call {
                    try await $0.listDecisions(query: .init(open: true, limit: 200)).ok.body.json
                }
                let known = Set(newest.map(\.id))
                return newest + waiting.filter { !known.contains($0.id) }
            },
            upserts: ["decision.made", "decision.answered"],
            version: { _ in .distantPast },
            order: { $0.id > $1.id }
        )
    }
}

extension LiveStore.Rules where Record == DecisionKind {
    /// The kinds of decision Core makes, with how far each is trusted. The latest word wins.
    public static var decisionKinds: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listDecisionKinds().ok.body.json }
            },
            upserts: ["decision_kind.changed"],
            version: { _ in .distantPast },
            order: { $0.id > $1.id }
        )
    }
}

extension LiveStore.Rules where Record == DecisionModel {
    /// The catalog of decision models, by name. `deciders.changed` carries no record (a deleted one has none), so
    /// it loads the list again (`Part.reloaded`).
    public static var decisionModels: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listDeciders().ok.body.json }
            },
            upserts: [],
            version: { _ in .distantPast },
            order: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        )
    }
}

extension LiveStore.Rules where Record == SshKey {
    /// The keys Core keeps, by name. A key never changes once made (who uses it comes from the hosts).
    public static var sshKeys: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listSshKeys().ok.body.json }
            },
            upserts: ["ssh_key.created"],
            removes: ["ssh_key.deleted"],
            version: \.createdAt,
            order: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        )
    }
}

extension LiveStore.Rules where Record == BrainMemory {
    /// What the Brain knows, in the order an AI Session is told it: the memories for every project, then each
    /// project's, rules before the rest, the newest first. A change's event carries no record (a deleted memory has
    /// none), so `memory.changed` loads the list again (`Part.reloaded`).
    public static var memories: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listMemories().ok.body.json }
            },
            upserts: [],
            version: \.updatedAt,
            order: { one, other in
                let places = (one.projectId ?? "", other.projectId ?? "")
                if places.0 != places.1 { return places.0 < places.1 }
                let kinds = Components.Schemas.MemoryKind.allCases
                let ranks = (kinds.firstIndex(of: one.kind) ?? 0, kinds.firstIndex(of: other.kind) ?? 0)
                if ranks.0 != ranks.1 { return ranks.0 < ranks.1 }
                return one.createdAt != other.createdAt ? one.createdAt > other.createdAt : one.id < other.id
            }
        )
    }
}

extension LiveStore.Rules where Record == BrainSuggestion {
    /// The lessons that wait for an answer and those that ended lately, newest first. `suggestion.changed` carries
    /// no record, so it loads the list again (`Part.reloaded`).
    public static var suggestions: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listSuggestions().ok.body.json }
            },
            upserts: [],
            version: \.at,
            order: { $0.at != $1.at ? $0.at > $1.at : $0.id < $1.id }
        )
    }
}

/// Core's live records for one connection: what every screen lists. Load once, then feed it the event stream; a
/// `.resync` reloads everything.
@MainActor @Observable
public final class CoreStores {
    public let sessions = LiveStore(.sessions)
    public let projects = LiveStore(.projects)
    public let runners = LiveStore(.runners)
    public let logins = LiveStore(.logins)
    public let github = LiveStore(.github)
    public let terminals = LiveStore(.terminals)
    public let hosts = LiveStore(.hosts)
    public let sshKeys = LiveStore(.sshKeys)
    public let decisions = LiveStore(.decisions)
    public let decisionKinds = LiveStore(.decisionKinds)
    public let decisionModels = LiveStore(.decisionModels)
    public let memories = LiveStore(.memories)
    public let suggestions = LiveStore(.suggestions)
    /// Lore: live notes (summaries), Trash and folders. Their events carry no records, so a `note.*` or
    /// `note_folder.*` reloads all three (`follow`).
    public let notes = LiveStore(.notes)
    public let trashedNotes = LiveStore(.trashedNotes)
    public let noteFolders = LiveStore(.noteFolders)
    /// Each terminal's last printed line, live.
    public let terminalLines = TerminalLines()
    /// The threads of the sessions opened so far.
    public let histories = SessionHistories()
    /// Whether the live link to Core is up: nil before it first tries, false while it retries.
    public private(set) var reachable: Bool?

    /// Hears every event after the stores took it, for the few that no store keeps (`github.logged_in`).
    @ObservationIgnored public var onEvent: (@MainActor (Event) -> Void)?
    /// Hears the live link drop (false) and come up again (true), after Core restarted or the network came back: what
    /// it missed isn't always an event (Core's own update state and version).
    @ObservationIgnored public var onLink: (@MainActor (Bool) -> Void)?

    public init() {}

    /// The memory saved from the prompt at `seq` of a session ("remember: …", or a line picked from a search).
    public func memory(savedFrom seq: Int64, in session: String) -> BrainMemory? {
        memories.records.first { $0.source?.sessionId == session && $0.source?.seq == seq }
    }

    /// The stores, one per kind of record, for loading each on its own.
    enum Part: CaseIterable, Sendable {
        case sessions, projects, runners, logins, github, terminals, hosts, sshKeys, notes, trashedNotes, noteFolders
        case decisions, decisionKinds, decisionModels, memories, suggestions

        /// The lists an event changes without carrying the record: only those are loaded again.
        static func reloaded(by kind: String) -> [Part] {
            switch kind {
            case "note.created", "note.updated": [.notes]
            case "note.trashed", "note.restored": [.notes, .trashedNotes]
            case "note.deleted": [.trashedNotes]
            case _ where kind.hasPrefix("note_folder."): [.noteFolders]
            // A use changes the counts of several memories at once, and carries none of them.
            case "memory.changed", "memory.used": [.memories]
            case "suggestion.changed": [.suggestions]
            case "deciders.changed": [.decisionModels]
            default: []
            }
        }
    }

    /// Loads every store from REST, side by side; the first failure is thrown (the others still load).
    public func reload(using connection: CoreConnection) async throws(CoreError) {
        if let failure = await load(Part.allCases, using: connection).first?.error { throw failure }
    }

    /// Loads `parts` side by side, each on its own: one that fails leaves the others loaded. The ones that failed.
    func load(_ parts: [Part], using connection: CoreConnection) async -> [(part: Part, error: CoreError)] {
        // Tasks side by side, awaited in turn: a task group here trips the region checker (swift-swiftui skill).
        let tasks = parts.map { part in
            Task { @MainActor () -> (Part, CoreError?) in
                do throws(CoreError) {
                    switch part {
                    case .sessions: try await sessions.reload(using: connection)
                    case .projects: try await projects.reload(using: connection)
                    case .runners: try await runners.reload(using: connection)
                    case .logins: try await logins.reload(using: connection)
                    case .github: try await github.reload(using: connection)
                    case .terminals:
                        try await terminals.reload(using: connection)
                        terminalLines.seed(terminals.records)
                    case .hosts: try await hosts.reload(using: connection)
                    case .sshKeys: try await sshKeys.reload(using: connection)
                    case .notes: try await notes.reload(using: connection)
                    case .trashedNotes: try await trashedNotes.reload(using: connection)
                    case .noteFolders: try await noteFolders.reload(using: connection)
                    case .decisions: try await decisions.reload(using: connection)
                    case .decisionKinds: try await decisionKinds.reload(using: connection)
                    case .decisionModels: try await decisionModels.reload(using: connection)
                    case .memories: try await memories.reload(using: connection)
                    case .suggestions: try await suggestions.reload(using: connection)
                    }
                    return (part, nil)
                } catch {
                    return (part, error)
                }
            }
        }
        var failed: [(part: Part, error: CoreError)] = []
        for task in tasks {
            let (part, error) = await task.value
            if let error { failed.append((part, error)) }
        }
        return failed
    }

    /// Hands one event to the store it belongs to.
    public func apply(_ event: Event) {
        sessions.apply(event)
        projects.apply(event)
        runners.apply(event)
        logins.apply(event)
        github.apply(event)
        terminals.apply(event)
        hosts.apply(event)
        sshKeys.apply(event)
        decisions.apply(event)
        decisionKinds.apply(event)
        if event.kind == "github.login_failed" { github.refused(event) }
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
        let first = Task { await self.load(Part.allCases, using: connection).map(\.part) }
        defer { first.cancel() }
        // The last lines have their own stream (they're never in the event log).
        let lines = Task { await terminalLines.follow(connection) }
        defer { lines.cancel() }
        // nil while the first load runs; then the stores still to load (after a failure or a `.resync`). Only those are
        // asked again at the next event, so one that fails doesn't reload the others every time.
        var pending: [Part]?
        for try await message in connection.events() {
            var reload: [Part] = []
            switch message {
            case .resync:
                pending = Part.allCases
                histories.reset()
            case .event(let event):
                apply(event)
                reload = Part.reloaded(by: event.kind)
            case .link(let up):
                reachable = up
                onLink?(up)
            }
            if pending == nil { pending = await first.value }
            // ponytail: one reload per Lore event; coalesce them if a busy note makes the lists lag.
            if !reload.isEmpty { pending = (pending ?? []) + reload.filter { !(pending ?? []).contains($0) } }
            if let parts = pending, !parts.isEmpty { pending = await load(parts, using: connection).map(\.part) }
        }
    }
}

extension LiveStore where Record == GitHubConnection {
    /// `github.login_failed` with an id: GitHub refused that connection's stored token, so it is expired now.
    func refused(_ event: Event) {
        guard let id = (try? event.data(as: GitHubLoginFailed.self))?.id else { return }
        edit(id) { $0.state = .expired }
    }

    /// Every owner the connections reach, each once, in the connections' order.
    public var owners: [String] {
        var seen = Set<String>()
        return records.flatMap(\.owners).filter { seen.insert($0.lowercased()).inserted }
    }
}

/// `github.login_failed`'s data: why, and the connection whose token was refused, when it was a stored one.
public struct GitHubLoginFailed: Decodable, Sendable {
    public let reason: String?
    public let id: String?
}
