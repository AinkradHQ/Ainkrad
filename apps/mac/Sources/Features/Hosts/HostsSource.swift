import AinkradKit
import Foundation
import Observation

/// Where Hosts gets its hosts and keys and sends what a person does: Core (`CoreHostsSource`), or the made-up one the
/// preview and the tests use. One door, so every screen and test goes through the same calls.
@MainActor
protocol HostsSource: AnyObject {
    var hosts: [HostItem] { get }
    var keys: [SshKeyItem] { get }
    /// The first load finished: until then an empty list means "nobody knows yet".
    var loaded: Bool { get }

    func create(_ fields: HostFields, password: PasswordChange) async throws(CoreError) -> HostItem
    func update(_ id: String, _ fields: HostFields, password: PasswordChange) async throws(CoreError) -> HostItem
    func delete(_ id: String) async throws(CoreError)
    /// Adds every host of a batch at once (Import from ~/.ssh/config).
    func importHosts(_ batch: [ImportItem]) async throws(CoreError) -> [HostItem]
    /// Asks a machine whether it can reach the host now.
    func check(_ id: String, from machineID: String?) async throws(CoreError) -> HostItem
    /// The host's SSH keys as the machine sees them; with `trust`, the machine adds the keys with those fingerprints.
    func hostKeys(_ id: String, from machineID: String, trust: [String]) async throws(CoreError) -> HostKeys
    /// Opens a terminal running ssh to the host on a machine; its id. The terminal is in the terminal store already.
    func connect(_ id: String, from machineID: String, cols: Int, rows: Int) async throws(CoreError) -> String
    /// Ends a terminal `connect` opened that nobody waits for any more.
    func endTerminal(_ id: String) async throws(CoreError)
    /// A host's recent sessions, newest first, as last loaded (`loadSessions`).
    func sessions(of id: String) -> [HostSession]
    /// Loads a host's recent sessions; a view that lists them asks when it shows.
    func loadSessions(of id: String) async
    /// The last load of a host's recent sessions failed: the list says so instead of looking empty or old.
    func sessionsFailed(of id: String) -> Bool
    /// One of Core's events, for what no store keeps (the recent sessions).
    func heard(_ event: Event)

    func generateKey(named name: String) async throws(CoreError) -> SshKeyItem
    func importKey(named name: String, privateKey: String) async throws(CoreError) -> SshKeyItem
    func deleteKey(_ id: String) async throws(CoreError)
}

/// What a machine knows of a host's SSH keys before a first connect: known, or the keys to compare (the fingerprint
/// card).
struct HostKeys: Equatable, Sendable {
    struct Key: Equatable, Sendable, Identifiable {
        let type: String
        let fingerprint: String
        var id: String { fingerprint }
    }
    let known: Bool
    var keys: [Key] = []
}
