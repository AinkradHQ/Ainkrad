import Foundation
import Testing

@testable import AinkradKit

/// Hosts and SSH keys follow Core's events like every other store: created and updated hosts land in name order, a
/// deleted one leaves and stays gone, keys come and go.
@MainActor
struct HostStoresTests {
    private func at(_ minute: Int) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + Double(minute) * 60) }

    private func host(_ id: String, _ name: String, at minute: Int) -> CoreHost {
        CoreHost(
            id: id, name: name, hostname: "\(name).example.dev", port: 22, auth: .init(kind: .agent), forwards: [],
            options: .init(), projects: [], status: .unknown, createdAt: at(0), updatedAt: at(minute))
    }

    private func key(_ id: String, _ name: String) -> SshKey {
        SshKey(
            id: id, name: name, _type: "ssh-ed25519", publicKey: "ssh-ed25519 AAAA \(name)", fingerprint: "SHA256:x",
            createdAt: at(0), usedBy: [])
    }

    private func event(_ kind: String, subject: String, data: some Encodable, minute: Int) throws -> Event {
        let json = try JSONSerialization.jsonObject(with: try CoreJSON.encoder().encode(data))
        let envelope: [String: Any] = [
            "seq": minute, "at": ISO8601DateFormatter().string(from: at(minute)), "kind": kind, "subject": subject,
            "data": json,
        ]
        return try Event(json: try JSONSerialization.data(withJSONObject: envelope))
    }

    @Test func hostEventsAddChangeAndRemoveHosts() throws {
        let stores = CoreStores()
        stores.apply(try event("host.created", subject: "hst_2", data: host("hst_2", "web", at: 1), minute: 1))
        stores.apply(try event("host.created", subject: "hst_1", data: host("hst_1", "db", at: 1), minute: 1))
        stores.apply(try event("host.updated", subject: "hst_2", data: host("hst_2", "api", at: 2), minute: 2))
        #expect(stores.hosts.records.map(\.name) == ["api", "db"])
        stores.apply(try event("host.deleted", subject: "hst_1", data: ["id": "hst_1"], minute: 3))
        // A late copy from before the delete doesn't bring it back.
        stores.apply(try event("host.updated", subject: "hst_1", data: host("hst_1", "db", at: 2), minute: 2))
        #expect(stores.hosts.records.map(\.id) == ["hst_2"])
    }

    @Test func keyEventsAddAndRemoveKeys() throws {
        let stores = CoreStores()
        stores.apply(try event("ssh_key.created", subject: "key_2", data: key("key_2", "lab"), minute: 1))
        stores.apply(try event("ssh_key.created", subject: "key_1", data: key("key_1", "deploy"), minute: 1))
        #expect(stores.sshKeys.records.map(\.name) == ["deploy", "lab"])
        stores.apply(try event("ssh_key.deleted", subject: "key_2", data: ["id": "key_2"], minute: 2))
        #expect(stores.sshKeys.records.map(\.id) == ["key_1"])
    }
}
