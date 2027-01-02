import AinkradKit
import Foundation
import Observation

/// Hosts from Core: the live host and key stores (loaded once, then kept by `host.*` and `ssh_key.*` events), and the
/// calls of the contract's Hosts routes. Each answer goes into its store at once, before its event arrives.
@MainActor @Observable
final class CoreHostsSource: HostsSource, CoreSourced {
    @ObservationIgnored let stores: CoreStores
    @ObservationIgnored let core: () -> CoreConnection?
    /// Each host's key and jump host as last heard, so a connect's `host.updated` doesn't reload every key.
    @ObservationIgnored private var signsWith: [String: KeyUse] = [:]

    init(stores: CoreStores, core: @escaping () -> CoreConnection?) {
        self.stores = stores
        self.core = core
    }

    var hosts: [HostItem] { stores.hosts.records.map(HostItem.init) }

    /// The keys, each with Core's own count of the hosts that use it (`used_by`, chains included): one source. Core
    /// sends no event when it changes, so the keys are loaded again after each host change (`heard`).
    var keys: [SshKeyItem] {
        stores.sshKeys.records.map { key in
            SshKeyItem(
                id: key.id, name: key.name, type: key._type.replacingOccurrences(of: "ssh-", with: ""),
                publicKey: key.publicKey, fingerprint: key.fingerprint, usedBy: key.usedBy.count)
        }
    }

    var loaded: Bool { stores.hosts.loaded }

    func create(_ fields: HostFields, password: PasswordChange) async throws(CoreError) -> HostItem {
        let body = Components.Schemas.NewHost(fields, password: password)
        let host = try await connection().call { try await $0.createHost(body: .json(body)).created.body.json }
        stores.hosts.upsert(host)
        return HostItem(host)
    }

    func update(_ id: String, _ fields: HostFields, password: PasswordChange) async throws(CoreError) -> HostItem {
        let body = Components.Schemas.EditHost(fields, password: password)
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
            var host = Components.Schemas.NewHost(item.fields)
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

    func hostKeys(_ id: String, from machineID: String, trust: [String]) async throws(CoreError) -> HostKeys {
        let answer = try await connection().call {
            try await $0.hostKeys(
                path: .init(id: id), body: .json(.init(runnerId: machineID, trust: trust.isEmpty ? nil : trust))
            ).ok.body.json
        }
        return HostKeys(
            known: answer.known, keys: (answer.keys ?? []).map { .init(type: $0._type, fingerprint: $0.fingerprint) })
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

    func endTerminal(_ id: String) async throws(CoreError) {
        _ = try await connection().call { try await $0.deleteTerminal(path: .init(id: id)) }
        stores.terminals.remove(id)
    }

    /// Each shown host's recent sessions, from Core's connection history (it outlives the terminals, which Core removes
    /// an hour after they end).
    private var connections: [String: [HostSession]] = [:]
    private var failed: Set<String> = []

    func sessionsFailed(of id: String) -> Bool { failed.contains(id) }

    func sessions(of id: String) -> [HostSession] { connections[id] ?? [] }

    /// Each host's newest load: an answer to an older one (they can arrive out of order) is dropped.
    private var generations: [String: Int] = [:]

    func loadSessions(of id: String) async {
        let generation = (generations[id] ?? 0) + 1
        generations[id] = generation
        guard let core = core() else {
            failed.insert(id)
            return
        }
        let rows = try? await core.call {
            try await $0.listHostConnections(path: .init(id: id), query: .init(limit: HostsLayout.recentSessions))
                .ok.body.json
        }
        guard generations[id] == generation else { return }
        guard let rows else {
            failed.insert(id)
            return
        }
        failed.remove(id)
        connections[id] = rows.map { row in
            HostSession(
                id: row.terminalId, machineName: stores.runners[row.runnerId]?.name ?? "a machine",
                startedAt: row.startedAt, duration: row.endedAt.map { $0.timeIntervalSince(row.startedAt) },
                running: row.state == .running)
        }
    }

    /// Core sends no event for the connection history, nor for a key's `used_by`. A shown host's recent sessions are
    /// loaded again when the host changes (each connect says `host.updated`) or one of its terminals opens or ends; the
    /// keys only when a host's key or jump host changed (`used_by` counts chains), not on every connect.
    func heard(_ event: Event) {
        if event.kind == "host.deleted" { connections[event.subject] = nil }
        if keysChange(event), let core = core() {
            Task { try? await stores.sshKeys.reload(using: core) }
        }
        guard let host = Self.host(of: event, shown: connections), connections[host] != nil else { return }
        Task { await loadSessions(of: host) }
    }

    /// Whether a `host.*` event changes what a key's `used_by` counts: the host's key or jump host, as last heard. A
    /// host not heard of yet counts as changed once.
    func keysChange(_ event: Event) -> Bool {
        guard event.kind.hasPrefix("host.") else { return false }
        let was = signsWith[event.subject]
        if event.kind == "host.deleted" {
            signsWith[event.subject] = nil
            return was.map { $0 != KeyUse() } ?? true
        }
        guard let host = try? event.data(as: CoreHost.self) else { return true }
        let now = KeyUse(key: host.auth.keyId, jump: host.jumpHostId)
        signsWith[event.subject] = now
        return was.map { $0 != now } ?? (now != KeyUse())
    }

    /// The two things a host does that a key's `used_by` counts.
    private struct KeyUse: Equatable {
        var key: String?
        var jump: String?
    }

    /// The host whose sessions an event changes: the host itself (`host.updated`), or the host of a terminal that
    /// opened, changed or ended (by its `host_id`, or by a session already listed for a `terminal.deleted`).
    static func host(of event: Event, shown: [String: [HostSession]]) -> String? {
        if event.kind == "host.updated" { return event.subject }
        guard event.kind.hasPrefix("terminal.") else { return nil }
        return (try? event.data(as: Terminal.self))?.hostId
            ?? shown.first { $0.value.contains { $0.id == event.subject } }?.key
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
                usedBy: 0)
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
            case .behindJump: .behindJump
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
                name: host.name, group: host.group.flatMap { $0.isEmpty ? nil : $0 } ?? HostDraft.defaultGroup,
                user: host.user ?? "", hostname: host.hostname,
                port: host.port, auth: auth, jumpHostID: host.jumpHostId,
                forwards: host.forwards.map {
                    HostForward(localPort: $0.localPort, remoteHost: $0.remoteHost, remotePort: $0.remotePort)
                },
                options: pairs.compactMap { name, value in value.map { HostOption(name: name, value: $0) } },
                projects: host.projects, notes: host.notes ?? "", os: host.os ?? ""),
            lastConnectedAt: host.lastConnectedAt,
            reach: reach, checkedAt: host.checkedAt, hasPassword: host.hasPassword ?? false)
    }
}

extension HostFields {
    /// The parts Add Host and Edit Host send alike, as the contract writes them.
    fileprivate var wireAuth: Components.Schemas.HostAuth {
        switch auth {
        case .agent: .init(kind: .agent)
        case .password: .init(kind: .password)
        case .key(let id): .init(kind: .key, keyId: id)
        }
    }

    fileprivate var wireForwards: [Components.Schemas.Forward] {
        forwards.map { .init(localPort: $0.localPort, remoteHost: $0.remoteHost, remotePort: $0.remotePort) }
    }

    fileprivate var wireOptions: Components.Schemas.SshOptions {
        let option = { (name: String) in options.first { $0.name == name }?.value }
        return .init(
            connectTimeout: option("ConnectTimeout"), serverAliveInterval: option("ServerAliveInterval"),
            serverAliveCountMax: option("ServerAliveCountMax"),
            strictHostKeyChecking: option("StrictHostKeyChecking").flatMap { .init(rawValue: $0) },
            compression: option("Compression").flatMap { .init(rawValue: $0) })
    }
}

extension Components.Schemas.NewHost {
    /// What Add Host (and Import) sends: an empty field is left out; a password only when one was typed.
    init(_ f: HostFields, password: PasswordChange = .keep) {
        func text(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
        self.init(
            name: f.name, group: text(f.group), user: text(f.user), hostname: f.hostname, port: f.port,
            auth: f.wireAuth, jumpHostId: text(f.jumpHostID), forwards: f.wireForwards, options: f.wireOptions,
            projects: f.projects, notes: text(f.notes), os: text(f.os))
        if case .set(let typed) = password { self.password = typed }
    }
}

extension Components.Schemas.EditHost {
    /// What Edit Host sends: every field, "" for an emptied one, which Core reads as clearing it (a nil would be left
    /// out and change nothing). The password goes only when it changes: typed, or "" to clear it.
    init(_ f: HostFields, password: PasswordChange = .keep) {
        self.init(
            name: f.name, group: f.group, user: f.user, hostname: f.hostname, port: f.port, auth: f.wireAuth,
            jumpHostId: f.jumpHostID ?? "", forwards: f.wireForwards, options: f.wireOptions, projects: f.projects,
            notes: f.notes, os: f.os)
        switch password {
        case .keep: break
        case .set(let typed): self.password = typed
        case .clear: self.password = ""
        }
    }
}
