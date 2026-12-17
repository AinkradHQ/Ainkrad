import AinkradKit
import Foundation

/// Hosts from Core: the live host and key stores (loaded once, then kept by `host.*` and `ssh_key.*` events), and the
/// calls of the contract's Hosts routes. Each answer goes into its store at once, before its event arrives.
@MainActor
final class CoreHostsSource: HostsSource {
    let stores: CoreStores
    private let core: () -> CoreConnection?

    init(stores: CoreStores, core: @escaping () -> CoreConnection?) {
        self.stores = stores
        self.core = core
    }

    var hosts: [HostItem] { stores.hosts.records.map(HostItem.init) }

    /// Who uses a key comes from the hosts (Core sends no event when it changes): hosts that sign in with it, and hosts
    /// that jump through one of those.
    var keys: [SshKeyItem] {
        let all = stores.hosts.records
        return stores.sshKeys.records.map { key in
            let direct = Set(all.filter { $0.auth.keyId == key.id && $0.auth.kind == .key }.map(\.id))
            let jumpers = all.filter { $0.jumpHostId.map(direct.contains) ?? false }.map(\.id)
            return SshKeyItem(
                id: key.id, name: key.name, type: key._type.replacingOccurrences(of: "ssh-", with: ""),
                publicKey: key.publicKey, fingerprint: key.fingerprint, createdAt: key.createdAt,
                usedBy: direct.union(jumpers).count)
        }
    }

    var loaded: Bool { stores.hosts.loaded }

    private func connection() throws(CoreError) -> CoreConnection {
        guard let core = core() else { throw .unreachable }
        return core
    }

    func create(_ fields: HostFields) async throws(CoreError) -> HostItem {
        let body = Components.Schemas.NewHost(fields, clearing: false)
        let host = try await connection().call { try await $0.createHost(body: .json(body)).created.body.json }
        stores.hosts.upsert(host)
        return HostItem(host)
    }

    func update(_ id: String, _ fields: HostFields) async throws(CoreError) -> HostItem {
        let body = Components.Schemas.NewHost(fields, clearing: true)
        let host = try await connection().call {
            try await $0.updateHost(path: .init(id: id), body: .json(body)).ok.body.json
        }
        stores.hosts.upsert(host)
        return HostItem(host)
    }

    func delete(_ id: String) async throws(CoreError) {
        _ = try await connection().call { try await $0.deleteHost(path: .init(id: id)).noContent }
        stores.hosts.remove(id)
    }

    func importHosts(_ batch: [ImportItem]) async throws(CoreError) -> [HostItem] {
        let items = batch.map { item in
            var host = Components.Schemas.NewHost(item.fields, clearing: false)
            host.jumpHost = item.jump
            return host
        }
        let made = try await connection().call {
            try await $0.importHosts(body: .json(.init(hosts: items))).created.body.json
        }
        made.forEach(stores.hosts.upsert)
        return made.map(HostItem.init)
    }

    func check(_ id: String, from machineID: String?) async throws(CoreError) -> HostItem {
        let host = try await connection().call {
            try await $0.checkHost(path: .init(id: id), body: .json(.init(runnerId: machineID))).ok.body.json
        }
        stores.hosts.upsert(host)
        return HostItem(host)
    }

    func connect(_ id: String, from machineID: String, cols: Int, rows: Int) async throws(CoreError) -> String {
        let terminal = try await connection().call {
            try await $0.connectHost(
                path: .init(id: id), body: .json(.init(runnerId: machineID, cols: cols, rows: rows))
            ).created.body.json
        }
        stores.terminals.upsert(terminal)
        return terminal.id
    }

    /// A host's terminals, newest first: running ones and those that ended (Core keeps an ended one for an hour).
    func sessions(of id: String) -> [HostSession] {
        stores.terminals.records.filter { $0.hostId == id }
            .sorted { $0.createdAt > $1.createdAt }
            .map { t in
                HostSession(
                    id: t.id, machineName: stores.runners[t.runnerId]?.name ?? "a machine", startedAt: t.createdAt,
                    duration: t.endedAt.map { $0.timeIntervalSince(t.createdAt) }, running: t.state != .ended)
            }
    }

    func generateKey(named name: String) async throws(CoreError) -> SshKeyItem {
        try await makeKey(name: name, privateKey: nil)
    }

    func importKey(named name: String, privateKey: String) async throws(CoreError) -> SshKeyItem {
        try await makeKey(name: name, privateKey: privateKey)
    }

    private func makeKey(name: String, privateKey: String?) async throws(CoreError) -> SshKeyItem {
        let key = try await connection().call {
            try await $0.createSshKey(body: .json(.init(name: name, privateKey: privateKey))).created.body.json
        }
        stores.sshKeys.upsert(key)
        return keys.first { $0.id == key.id }
            ?? SshKeyItem(
                id: key.id, name: key.name, type: key._type, publicKey: key.publicKey, fingerprint: key.fingerprint,
                createdAt: key.createdAt, usedBy: 0)
    }

    func deleteKey(_ id: String) async throws(CoreError) {
        _ = try await connection().call { try await $0.deleteSshKey(path: .init(id: id)).noContent }
        stores.sshKeys.remove(id)
    }
}

extension HostItem {
    /// Core's host as Hosts shows it.
    init(_ host: CoreHost) {
        let auth: HostAuth =
            switch host.auth.kind {
            case .agent: .agent
            case .password: .password
            case .key: host.auth.keyId.map { .key(id: $0) } ?? .agent
            }
        let options = host.options
        let reach: HostReach =
            switch host.status {
            case .reachable: .reachable
            case .offline: .offline
            case .unknown: .unknown
            }
        let pairs: [(String, String?)] = [
            ("ServerAliveInterval", options.serverAliveInterval), ("ServerAliveCountMax", options.serverAliveCountMax),
            ("ConnectTimeout", options.connectTimeout),
            ("StrictHostKeyChecking", options.strictHostKeyChecking?.rawValue),
            ("Compression", options.compression?.rawValue),
        ]
        self.init(
            id: host.id,
            fields: HostFields(
                name: host.name, group: host.group ?? "", user: host.user ?? "", hostname: host.hostname,
                port: host.port, auth: auth, jumpHostID: host.jumpHostId,
                forwards: host.forwards.map {
                    HostForward(localPort: $0.localPort, remoteHost: $0.remoteHost, remotePort: $0.remotePort)
                },
                options: pairs.compactMap { name, value in value.map { HostOption(name: name, value: $0) } },
                projects: host.projects, notes: host.notes ?? ""),
            os: host.os, lastConnectedAt: host.lastConnectedAt,
            reach: reach, checkedAt: host.checkedAt)
    }
}

extension Components.Schemas.NewHost {
    /// What Add Host or Edit Host sends. `clearing`: an edit sends "" for an emptied field, which Core reads as
    /// clearing it (a nil would be left out and change nothing).
    init(_ f: HostFields, clearing: Bool) {
        func text(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } ?? (clearing ? "" : nil) }
        let option = { (name: String) in f.options.first { $0.name == name }?.value }
        let auth: Components.Schemas.HostAuth =
            switch f.auth {
            case .agent: .init(kind: .agent)
            case .password: .init(kind: .password)
            case .key(let id): .init(kind: .key, keyId: id)
            }
        self.init(
            name: f.name, group: text(f.group), user: text(f.user), hostname: f.hostname, port: f.port,
            auth: auth,
            jumpHostId: text(f.jumpHostID),
            forwards: f.forwards.map {
                .init(localPort: $0.localPort, remoteHost: $0.remoteHost, remotePort: $0.remotePort)
            },
            options: .init(
                connectTimeout: option("ConnectTimeout"), serverAliveInterval: option("ServerAliveInterval"),
                serverAliveCountMax: option("ServerAliveCountMax"),
                strictHostKeyChecking: option("StrictHostKeyChecking").flatMap { .init(rawValue: $0) },
                compression: option("Compression").flatMap { .init(rawValue: $0) }),
            projects: f.projects, notes: text(f.notes))
    }
}
