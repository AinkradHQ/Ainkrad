import Foundation

/// Add Host and Edit Host's choices (one sheet, `HostSheet`). Pasting `user@host:port` or a whole `ssh …` line into the
/// Host field splits it into User, Host and Port. The name follows the host until the person types one of their own.
struct HostDraft: Identifiable, Equatable {
    let id = UUID()
    /// The host being edited; nil adds one.
    var editing: String?
    var fields: HostFields
    /// The Host field as it reads: what was typed (a `:port` at its end included, and spaces, trimmed on save), or the
    /// host alone once a paste or an `@` split it.
    var hostText = ""
    /// The person typed a name: the host no longer fills it.
    var namedByHand = false
    /// Edit Host's Advanced is open (it opens by itself when something in it is set).
    var advanced = false
    /// Why a paste into Host couldn't be read ("Type it as user@host…"), said under it until the field changes.
    var pasteProblem: HostAddress.Problem?
    /// The password typed in the sheet: only ever here, sent once on save, never logged or put in an ssh command.
    var password = ""
    /// Edit Host: the host has a saved password (it is never fetched; the field only says so).
    var passwordSaved = false
    /// Edit Host: Clear was pressed, so the saved password goes on save.
    var clearingPassword = false

    init(fields: HostFields = HostFields(), editing: String? = nil, passwordSaved: Bool = false) {
        self.fields = fields
        hostText = fields.hostname
        self.editing = editing
        self.passwordSaved = passwordSaved
        if editing != nil {
            namedByHand = true
            advanced = fields.jumpHostID != nil || !fields.forwards.isEmpty || !fields.options.isEmpty
        }
    }

    /// The Host field changed. A paste (more than one character at once) or an `ssh …` line is read whole and split
    /// into User, Host and Port (a `-J` names a host Ainkrad has, when it can); a paste whose port isn't a number still
    /// splits, so the port says so under Port. Typed a key at a time, an `@` moves what is before it to User at once,
    /// and a `:` with digits at the end is the port (moved to Port, kept on view in Host), so nothing turns red on the
    /// way. Typed text is kept as it is, spaces too: it is trimmed on paste and on save.
    mutating func host(_ text: String, hosts: [HostItem]) {
        let pasted = text.count - hostText.count > 1
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hadPort = Self.split(hostText).port != nil
        pasteProblem = nil
        if pasted || trimmed.hasPrefix("ssh "), let read = HostAddress.parse(trimmed) {
            paste(read, trimmed, hosts: hosts)
            return
        }
        let parts = Self.split(text)
        if let user = parts.user {
            fields.user = user.trimmingCharacters(in: .whitespaces)
            hostText = String(text[text.index(after: text.lastIndex(of: "@")!)...])
        } else {
            hostText = text
        }
        if let port = parts.port, port.allSatisfy(\.isASCII), port.allSatisfy(\.isNumber) {
            fields.hostname = parts.host
            if let number = Int(port.prefix(5)) { fields.port = number }
        } else {
            fields.hostname = parts.host + (parts.port.map { ":" + $0 } ?? "")
            // The `:port` went away: Port goes back to its own value.
            if hadPort { fields.port = HostAddress.defaultPort }
        }
        if !namedByHand { fields.name = fields.hostname }
    }

    private mutating func paste(
        _ read: Result<HostAddress, HostAddress.Problem>, _ trimmed: String, hosts: [HostItem]
    ) {
        switch read {
        case .success(let address):
            if !address.user.isEmpty { fields.user = address.user }
            fields.hostname = address.hostname
            fields.port = address.port
            if let jump = address.jump, let host = SSHConfig.jumpTarget(jump, among: hosts) {
                fields.jumpHostID = host.id
            }
            if !namedByHand { fields.name = fields.hostname }
        case .failure(.port) where !trimmed.hasPrefix("ssh "):
            // `host:abc`: split all the same, so fixing Port is enough.
            let parts = Self.split(trimmed)
            if let user = parts.user { fields.user = user }
            fields.hostname = parts.host
            fields.port = 0
            if !namedByHand { fields.name = fields.hostname }
        case .failure(let problem):
            // Kept as typed, so it can be fixed in place; the name waits for an address it can read.
            fields.hostname = trimmed
            pasteProblem = problem == .noHost ? nil : problem
        }
        hostText = fields.hostname
    }

    /// The Port field changed: a paste's problem goes, and a `:port` typed in Host gives way to it.
    mutating func port(_ text: String) {
        fields.port = Int(text.filter(\.isNumber).prefix(5)) ?? 0
        pasteProblem = nil
        if Self.split(hostText).port != nil { hostText = fields.hostname }
    }

    /// `user@host:port` as typed, split without judging it: the user (with an `@`), the host, and what follows its one
    /// `:` (nil without one, and for an IPv6 address, which has more).
    static func split(_ text: String) -> (user: String?, host: String, port: String?) {
        var rest = Substring(text)
        var user: String?
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
        }
        if rest.filter({ $0 == ":" }).count == 1, let colon = rest.firstIndex(of: ":") {
            return (user, String(rest[..<colon]), String(rest[rest.index(after: colon)...]))
        }
        return (user, String(rest), nil)
    }

    mutating func name(_ text: String) {
        fields.name = text
        namedByHand = !text.isEmpty
        if text.isEmpty { fields.name = fields.hostname }
    }

    /// What is wrong with the address, by Core's rules; each is said under its own field.
    var addressProblem: HostAddress.Problem? {
        pasteProblem
            ?? HostAddress.problem(
                user: fields.user, hostname: fields.hostname.trimmingCharacters(in: .whitespacesAndNewlines),
                port: fields.port)
    }

    /// A forward with a port out of range or no far host, said under the forwards.
    var forwardProblem: String? {
        let bad = fields.forwards.contains {
            !HostAddress.ports.contains($0.localPort) || !HostAddress.ports.contains($0.remotePort)
                || !HostAddress.validHost($0.remoteHost)
        }
        return bad ? "Each forward needs a local port and a far host:port, ports from 1 to 65535." : nil
    }

    /// A saved password answers ssh's prompt only on a direct connection: through a jump host the hop would get it too,
    /// so Core refuses it, and ssh asks in the terminal instead.
    var passwordBlocked: Bool { fields.jumpHostID != nil }

    /// What the save does to the saved password: set it when one was typed, clear it on Clear (or when a jump host now
    /// stands in its way), else leave it. With another way to sign in nothing is sent: Core drops it by itself.
    var passwordChange: PasswordChange {
        guard fields.auth == .password else { return .keep }
        if passwordBlocked { return passwordSaved ? .clear : .keep }
        if !password.isEmpty { return .set(password) }
        return clearingPassword && passwordSaved ? .clear : .keep
    }

    /// After the save, a password will be saved for it: one typed now, or the saved one left as it is.
    var savesPassword: Bool {
        fields.auth == .password && !passwordBlocked && (!password.isEmpty || (passwordSaved && !clearingPassword))
    }

    /// Core's rules for a password: at most 1024 characters, none of them a control character.
    var passwordProblem: String? {
        if password.count > Self.passwordMost { return "At most 1024 characters." }
        if password.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return "A password can’t hold tabs, line breaks or other control characters."
        }
        return nil
    }

    static let passwordMost = 1024

    /// Add (and Save) wait until nothing is wrong; each problem is said where it is.
    var canSave: Bool { addressProblem == nil && forwardProblem == nil && passwordProblem == nil }

    /// Ready to send: a name (the host's, when none was typed) and a group.
    var ready: HostFields {
        var f = fields
        f.hostname = f.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        f.name = f.name.trimmingCharacters(in: .whitespaces)
        if f.name.isEmpty { f.name = f.hostname }
        f.group = f.group.trimmingCharacters(in: .whitespaces)
        if f.group.isEmpty { f.group = HostDraft.defaultGroup }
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
    /// Hosts whose jump host stays out: they connect straight, as the person chose.
    var straight: Set<String> = []

    /// Where a picked host's `ProxyJump` leads. Never dropped without a word: `left` and `missing` wait for a choice.
    enum Jump: Equatable {
        case none
        /// A host Ainkrad has (its name).
        case known(String)
        /// Another host of this import, picked too.
        case along(String)
        /// Defined in this file but not picked: import it too, or connect straight.
        case left(String)
        /// Neither in Ainkrad nor in this file: it can only connect straight.
        case missing(String)
        /// The person chose to connect straight (the jump host as written).
        case straight(String)
    }

    init(found: SSHConfig.Found, hosts: [HostItem], group: String) {
        self.found = found
        self.group = group
        picked = Set(found.entries.filter { !SSHConfig.isAdded($0, among: hosts) }.map(\.alias))
    }

    /// A host picked or not; picking one also picks its jump host when this file defines it and Ainkrad lacks it.
    mutating func pick(_ alias: String, _ on: Bool, hosts: [HostItem]) {
        guard on else {
            picked.remove(alias)
            return
        }
        picked.insert(alias)
        if case .left(let jump) = self.jump(of: alias, hosts: hosts), !straight.contains(alias) { picked.insert(jump) }
    }

    func jump(of alias: String, hosts: [HostItem]) -> Jump {
        guard let jump = found.entries.first(where: { $0.alias == alias })?.jump else { return .none }
        if straight.contains(alias) { return .straight(jump) }
        if picked.contains(jump) { return .along(jump) }
        if let host = SSHConfig.jumpTarget(jump, among: hosts) { return .known(host.name) }
        if found.entries.contains(where: { $0.alias == jump }) { return .left(jump) }
        return .missing(jump)
    }

    /// Ready when every picked host's jump host is settled (none waits on a choice).
    func ready(hosts: [HostItem]) -> Bool {
        !picked.isEmpty
            && picked.allSatisfy { alias in
                switch jump(of: alias, hosts: hosts) {
                case .left, .missing: false
                default: true
                }
            }
    }

    /// What to send: the picked hosts in the group chosen, each with its jump host's name (Core links it), none for a
    /// host that connects straight.
    func items(hosts: [HostItem]) -> [ImportItem] {
        found.entries.filter { picked.contains($0.alias) }.map { entry in
            var fields = entry.fields
            fields.group = group
            let jump: String? =
                switch jump(of: entry.alias, hosts: hosts) {
                case .known(let name), .along(let name): name
                default: nil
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
