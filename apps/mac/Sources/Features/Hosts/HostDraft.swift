import Foundation

/// Add Host and Edit Host's choices: the one big field, and the small fields it fills, which stay editable and write
/// back into it. The name follows the host until the person types one of their own.
struct HostDraft: Identifiable, Equatable {
    let id = UUID()
    /// The host being edited; nil adds one.
    var editing: String?
    var typed = ""
    var fields: HostFields
    /// The person typed a name: the host no longer fills it.
    var namedByHand = false
    var advanced = false
    /// What the big field couldn't read, said under it.
    var parseProblem: HostAddress.Problem?

    init(fields: HostFields = HostFields(), editing: String? = nil) {
        self.fields = fields
        self.editing = editing
        if editing != nil {
            typed = HostWords.target(fields)
            namedByHand = true
            advanced = fields.jumpHostID != nil || !fields.forwards.isEmpty || !fields.options.isEmpty
        }
    }

    /// The big field changed: what it reads fills the small fields; a `-J` names a host Ainkrad has, when it can.
    mutating func type(_ text: String, hosts: [HostItem]) {
        typed = text
        switch HostAddress.parse(text) {
        case nil: parseProblem = nil
        case .failure(let problem): parseProblem = problem
        case .success(let address):
            parseProblem = nil
            fields.user = address.user
            fields.hostname = address.hostname
            fields.port = address.port
            if !namedByHand { fields.name = address.hostname }
            if let jump = address.jump, let host = SSHConfig.jumpTarget(jump, among: hosts) {
                fields.jumpHostID = host.id
                advanced = true
            }
        }
    }

    /// A small field changed: it writes back into the big one.
    mutating func edited() { typed = HostWords.target(fields) }

    mutating func name(_ text: String) {
        fields.name = text
        namedByHand = !text.isEmpty
        if text.isEmpty { fields.name = fields.hostname }
    }

    /// What stops Add: the field's problem first, then Core's rules on what the small fields hold.
    var problem: HostAddress.Problem? {
        parseProblem ?? HostAddress.problem(user: fields.user, hostname: fields.hostname, port: fields.port)
    }

    /// Ready to send: a name (the host's, when none was typed) and a group.
    var ready: HostFields {
        var f = fields
        f.name = f.name.trimmingCharacters(in: .whitespaces)
        if f.name.isEmpty { f.name = f.hostname }
        f.group = f.group.trimmingCharacters(in: .whitespaces)
        if f.group.isEmpty { f.group = HostDraft.defaultGroup }
        f.forwards = f.forwards.filter { HostAddress.ports.contains($0.localPort) && !$0.remoteHost.isEmpty }
        f.options = f.options.filter { !$0.value.isEmpty }
        return f
    }

    /// Advanced's one-line summary once something is set: "via bastion.lab · 1 forward · 1 option".
    func advancedSummary(hosts: [HostItem]) -> String {
        var parts: [String] = []
        if let jump = fields.jumpHostID, let host = hosts.first(where: { $0.id == jump }) {
            parts.append("via \(host.name)")
        }
        if !fields.forwards.isEmpty {
            parts.append(fields.forwards.count == 1 ? "1 forward" : "\(fields.forwards.count) forwards")
        }
        if !fields.options.isEmpty {
            parts.append(fields.options.count == 1 ? "1 option" : "\(fields.options.count) options")
        }
        return parts.isEmpty ? "Jump host, port forwards, extra options" : parts.joined(separator: " · ")
    }

    static let defaultGroup = "Hosts"

    /// The `-o` options a host may carry, and the values each takes (nil: a number): none of them runs a command or
    /// reads a file (no ProxyCommand). Core holds the same list (`SshOptions`).
    static let allowedOptions: [(name: String, values: [String]?)] = [
        ("ServerAliveInterval", nil), ("ServerAliveCountMax", nil), ("ConnectTimeout", nil),
        ("StrictHostKeyChecking", ["ask", "accept-new"]), ("Compression", ["yes", "no"]),
    ]
}

/// Import from ~/.ssh/config: what was found, which are picked (all that aren't in Ainkrad yet), and the group they go
/// to.
struct ImportDraft: Identifiable, Equatable {
    let id = UUID()
    var found: SSHConfig.Found
    var picked: Set<String>
    var group: String

    init(found: SSHConfig.Found, hosts: [HostItem], group: String) {
        self.found = found
        self.group = group
        picked = Set(found.entries.filter { !SSHConfig.isAdded($0, among: hosts) }.map(\.alias))
    }

    /// What to send: the picked hosts in the group chosen, each `ProxyJump` as the name of its jump host, when that host
    /// comes in this import (by its alias) or is in Ainkrad already; Core links them.
    func items(hosts: [HostItem]) -> [ImportItem] {
        let picked = found.entries.filter { self.picked.contains($0.alias) }
        let aliases = Set(picked.map(\.alias))
        return picked.map { entry in
            var fields = entry.fields
            fields.group = group
            let jump = entry.jump.flatMap { jump in
                aliases.contains(jump) ? jump : SSHConfig.jumpTarget(jump, among: hosts)?.name
            }
            return ImportItem(fields: fields, jump: jump)
        }
    }
}

/// One host of an import, its jump host by name.
struct ImportItem: Hashable, Sendable {
    var fields: HostFields
    var jump: String?
}
