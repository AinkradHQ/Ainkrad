import Foundation

/// Import from ~/.ssh/config: this Mac reads its own file and lists every host block in it. A block whose names are all
/// patterns (`Host *`, `Host *.lab`) is skipped and counted, `HostName`, `User` and `Port` fill the host, an
/// `IdentityFile` names the key, which the import can bring to Core (the hosts then sign in with it from any machine), and `ProxyJump` names the jump host, linked
/// when that host is imported too or already in Ainkrad.
enum SSHConfig {
    /// One `Host` block.
    struct Entry: Equatable, Sendable {
        /// The block's first name: what you'd type after ssh.
        var alias: String
        var user = ""
        var hostname = ""
        var port = HostAddress.defaultPort
        /// `ProxyJump`'s first hop, as written (`bastion`, `ubuntu@bastion.lab:22`).
        var jump: String?
        /// `IdentityFile`'s path, `~` expanded: the key the import can bring along to Core.
        var identityFile: String?

        /// The host it adds, before a group and a jump host are picked.
        var fields: HostFields {
            HostFields(name: alias, user: user, hostname: hostname.isEmpty ? alias : hostname, port: port)
        }
    }

    struct Found: Equatable, Sendable {
        var entries: [Entry]
        /// Blocks left out because every name in them is a pattern.
        var skipped: [String]
    }

    /// Where ssh reads it.
    static var url: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh/config") }

    /// ponytail: `Include`, `Match` and the defaults of `Host *` aren't followed; a host that relies on them imports
    /// with what its own block says. Follow them if people miss hosts.
    static func parse(_ text: String) -> Found {
        var found = Found(entries: [], skipped: [])
        var current: Entry?
        func close() {
            if let entry = current { found.entries.append(entry) }
            current = nil
        }
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            // `Keyword value`, `Keyword=value` or `Keyword = value`.
            let split = trimmed.firstIndex { $0 == " " || $0 == "\t" || $0 == "=" } ?? trimmed.endIndex
            let keyword = trimmed[..<split].lowercased()
            let value = trimmed[split...].trimmingCharacters(in: CharacterSet(charactersIn: " \t="))
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            switch keyword {
            case "host":
                close()
                let names = value.split(whereSeparator: \.isWhitespace).map(String.init)
                if let alias = names.first(where: { !isPattern($0) }) {
                    current = Entry(alias: alias)
                } else {
                    found.skipped.append(value)
                }
            case "match":
                close()
            default:
                guard current != nil else { continue }
                switch keyword {
                case "hostname": current?.hostname = value
                case "user": current?.user = value
                case "port": current?.port = Int(value) ?? HostAddress.defaultPort
                case "identityfile": current?.identityFile = (value as NSString).expandingTildeInPath
                case "proxyjump":
                    let first = value.split(separator: ",").first.map(String.init)
                    current?.jump = first == "none" ? nil : first
                default: break
                }
            }
        }
        close()
        return found
    }

    static func isPattern(_ name: String) -> Bool { name.contains { "*?!".contains($0) } }

    /// The host a `ProxyJump` names: one imported in the same batch (by alias) or one Ainkrad has (by name, or by its
    /// address).
    static func jumpTarget(_ jump: String, among hosts: [HostItem]) -> HostItem? {
        let address = HostAddress.parse(jump).flatMap { try? $0.get() }
        return hosts.first { $0.name == jump }
            ?? hosts.first { host in
                guard let address else { return false }
                // The port too (22 when left out): two hosts on one address can differ only by it.
                return host.fields.hostname == address.hostname && host.fields.port == address.port
                    && (address.user.isEmpty || host.fields.user == address.user)
            }
    }

    /// Already in Ainkrad: the same name, or the same user, host and port.
    static func isAdded(_ entry: Entry, among hosts: [HostItem]) -> Bool {
        let f = entry.fields
        return hosts.contains {
            $0.name == entry.alias
                || ($0.fields.hostname == f.hostname && $0.fields.user == f.user && $0.fields.port == f.port)
        }
    }
}
