import Foundation

/// What Add Host's one field understood: `deploy@web-3.harbor.dev:2222`, `ssh -p 2222 deploy@web-3`, `ssh://…`. The
/// same rules Core checks at its boundary (user and host characters, no leading `-`, the port's range), so a person
/// sees a problem while typing instead of after Add.
struct HostAddress: Equatable, Sendable {
    static let defaultPort = 22
    static let ports = 1...65535

    var user = ""
    var hostname = ""
    var port = defaultPort
    /// `-J` as typed (`ubuntu@bastion.lab`): matched to a host Ainkrad has, when there is one.
    var jump: String?

    /// Reads what a person typed or pasted; nil for nothing at all. A problem is said in words (`problem`).
    static func parse(_ typed: String) -> Result<HostAddress, Problem>? {
        var words = typed.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !words.isEmpty else { return nil }
        let command = words.first == "ssh"
        if command { words.removeFirst() }
        var address = HostAddress()
        var target: String?
        var login: String?
        var i = 0
        while i < words.count {
            let word = words[i]
            // `-p 2222` and `-p2222`, `-l user`, `-J jump`; any other flag (and its value, for the ones that take
            // one) is skipped: Add Host keeps only what a host is.
            if word.hasPrefix("-"), word.count >= 2 {
                let flag = word[word.index(after: word.startIndex)]
                let attached = String(word.dropFirst(2))
                let takesValue = "bcDEeFIiJLlmOopQRSWw".contains(flag)
                let value: String? =
                    !attached.isEmpty ? attached : takesValue && i + 1 < words.count ? words[i + 1] : nil
                if attached.isEmpty, takesValue { i += 1 }
                switch flag {
                case "p":
                    guard let text = value, let port = Int(text) else { return .failure(.port) }
                    address.port = port
                case "l": login = value
                case "J": address.jump = value
                default: break
                }
            } else if target == nil {
                target = word
            } else if command {
                // A command after the host (`ssh web-1 uptime`) isn't part of the host.
                break
            } else {
                // Without `ssh`, a second word is a typo inside the address ("web 3.harbor.dev").
                return .failure(.shape)
            }
            i += 1
        }
        guard var rest = target else { return .failure(.noHost) }
        if rest.hasPrefix("ssh://") { rest.removeFirst("ssh://".count) }
        let parts = split(rest)
        address.user = parts.user ?? login ?? ""
        address.hostname = parts.host
        if let port = parts.port {
            guard let number = Int(port) else { return .failure(.port) }
            address.port = number
        }
        if let problem = address.problem { return .failure(problem) }
        return .success(address)
    }

    /// `user@host:port` as typed, split without judging it: the user (with an `@`), the host, and what follows its
    /// port's `:` (nil without one). `[::1]:2222` is bracketed IPv6 with a port; a bare IPv6 address (more than one
    /// colon) has none. The one splitter: `parse` and Add Host's typing both use it.
    static func split(_ text: String) -> (user: String?, host: String, port: String?) {
        var rest = Substring(text)
        var user: String?
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
        }
        if rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
            let after = rest[rest.index(after: close)...]
            let host = String(rest[rest.index(after: rest.startIndex)..<close])
            return (user, host, after.hasPrefix(":") ? String(after.dropFirst()) : nil)
        }
        if rest.filter({ $0 == ":" }).count == 1, let colon = rest.firstIndex(of: ":") {
            return (user, String(rest[..<colon]), String(rest[rest.index(after: colon)...]))
        }
        return (user, String(rest), nil)
    }

    /// A port as typed in a field: its ASCII digits only, at most five; 0 for none (said as out of range).
    static func port(typed text: some StringProtocol) -> Int {
        Int(String(text.filter { $0.isASCII && $0.isNumber }.prefix(5))) ?? 0
    }

    /// What is wrong with it, by Core's rules; nil when it can be added.
    var problem: Problem? { Self.problem(user: user, hostname: hostname, port: port) }

    static func problem(user: String, hostname: String, port: Int) -> Problem? {
        if hostname.isEmpty { return .noHost }
        if !validHost(hostname) { return .host }
        if !user.isEmpty, !validUser(user) { return .user }
        if !ports.contains(port) { return .port }
        return nil
    }

    /// A DNS name or IPv4 address (letters, digits, `.`, `-`, `_`, starting with a letter or digit, so ssh never
    /// reads it as a flag), or an IPv6 address.
    static func validHost(_ host: String) -> Bool {
        let scalars = host.unicodeScalars
        guard host.count <= 253, let first = scalars.first, scalars.allSatisfy(\.isASCII) else { return false }
        if host.contains(":") {
            return scalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdefABCDEF:.").contains($0) }
        }
        return CharacterSet.alphanumerics.contains(first)
            && scalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || ".-_".unicodeScalars.contains($0) }
    }

    static func validUser(_ user: String) -> Bool {
        !user.hasPrefix("-") && user.count <= 64
            && user.unicodeScalars.allSatisfy {
                $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0))
            }
    }

    /// Why it can't be added, in words under the field.
    enum Problem: Error, Equatable, Sendable {
        case noHost, host, user, port, shape

        var words: String {
            switch self {
            case .noHost: "Type an address, like deploy@web-1.example.com."
            case .host: "A host name has letters, digits, dots and dashes, and starts with a letter or digit."
            case .user: "A user name has letters, digits, dots and dashes, and can’t start with a dash."
            case .port: "A port is a number from 1 to 65535."
            case .shape: "Type it as user@host or user@host:port."
            }
        }
    }
}
