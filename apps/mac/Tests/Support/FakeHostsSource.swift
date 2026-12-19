import AinkradKit
import Foundation
import Observation

@testable import AinkradMac

/// The made-up hosts and keys of the tests: in memory, answering at once, and
/// recording what it was asked.
@MainActor @Observable
final class FakeHostsSource: HostsSource {
    var hosts: [HostItem]
    var keys: [SshKeyItem]
    var loaded = true
    var recent: [String: [HostSession]] = [:]
    /// What was asked, in order ("connect h1 m1", "delete h2"). Never a password.
    private(set) var asked: [String] = []
    /// What each create and update did to the password, in order.
    private(set) var passwords: [PasswordChange] = []
    /// The next call fails with this, once.
    var failNext: CoreError?
    @ObservationIgnored private var nextID = 0

    init(hosts: [HostItem] = [], keys: [SshKeyItem] = []) {
        self.hosts = hosts
        self.keys = keys
    }

    private func call(_ words: String) throws(CoreError) {
        asked.append(words)
        if let failure = failNext {
            failNext = nil
            throw failure
        }
    }

    private func newID(_ prefix: String) -> String {
        nextID += 1
        return "\(prefix)\(nextID)"
    }

    func create(_ fields: HostFields, password: PasswordChange) async throws(CoreError) -> HostItem {
        try call("create \(fields.name)")
        passwords.append(password)
        let host = HostItem(id: newID("new"), fields: fields)
        hosts.append(host)
        return host
    }

    func update(_ id: String, _ fields: HostFields, password: PasswordChange) async throws(CoreError) -> HostItem {
        try call("update \(id)")
        passwords.append(password)
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { throw .notFound(message: "No such host") }
        hosts[index].fields = fields
        return hosts[index]
    }

    func delete(_ id: String) async throws(CoreError) {
        try call("delete \(id)")
        hosts.removeAll { $0.id == id }
    }

    func importHosts(_ batch: [ImportItem]) async throws(CoreError) -> [HostItem] {
        try call("import \(batch.map { $0.fields.name + ($0.jump.map { ">\($0)" } ?? "") }.joined(separator: ","))")
        let made = batch.map { HostItem(id: newID("imp"), fields: $0.fields) }
        hosts += made
        return made
    }

    func check(_ id: String, from machineID: String?) async throws(CoreError) -> HostItem {
        try call("check \(id)")
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { throw .notFound(message: "No such host") }
        hosts[index].checkedAt = .now
        return hosts[index]
    }

    func connect(_ id: String, from machineID: String, cols: Int, rows: Int) async throws(CoreError) -> String {
        try call("connect \(id) \(machineID)")
        return "term-\(id)"
    }

    func sessions(of id: String) -> [HostSession] { recent[id] ?? [] }

    func loadSessions(of id: String) async { asked.append("sessions \(id)") }

    func heard(_ event: Event) {}

    func sessionsFailed(of id: String) -> Bool { false }

    func generateKey(named name: String) async throws(CoreError) -> SshKeyItem {
        try call("generate \(name)")
        let key = SshKeyItem(
            id: newID("key"), name: name, type: "ed25519", publicKey: "ssh-ed25519 AAAA… \(name)",
            fingerprint: "SHA256:new", usedBy: 0)
        keys.append(key)
        return key
    }

    func importKey(named name: String, privateKey: String) async throws(CoreError) -> SshKeyItem {
        try call("importKey \(name)")
        let key = SshKeyItem(
            id: newID("key"), name: name, type: "ed25519", publicKey: "ssh-ed25519 AAAA… \(name)",
            fingerprint: "SHA256:imported", usedBy: 0)
        keys.append(key)
        return key
    }

    func deleteKey(_ id: String) async throws(CoreError) {
        try call("deleteKey \(id)")
        keys.removeAll { $0.id == id }
    }
}
