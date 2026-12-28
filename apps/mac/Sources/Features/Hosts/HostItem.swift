import AinkradUI
import Foundation
import SwiftUI

/// How ssh signs in to a host: the machine's own keys and agent (the default), a key kept in Ainkrad, or a password,
/// saved encrypted on Core (and given to ssh's prompt) or typed at the prompt each time.
enum HostAuth: Hashable, Sendable {
    case agent
    case key(id: String)
    case password

    var keyID: String? { if case .key(let id) = self { id } else { nil } }
}

/// `ssh -L local_port:remote_host:remote_port`.
struct HostForward: Hashable, Sendable {
    var localPort: Int
    var remoteHost: String
    var remotePort: Int

    /// "5433 → localhost:5432": the one way a forward is written, in the quick view and on the page.
    var words: String { "\(localPort) → \(HostWords.bracketed(remoteHost)):\(remotePort)" }
}

/// One extra `-o Name=value`, from the allow-list.
struct HostOption: Hashable, Sendable {
    var name: String
    var value: String
}

/// Whether a machine could reach the host the last time Core asked one: checked on show and on demand, never in a loop.
/// `behindJump`: it can't be dialled itself, and its outermost jump host answered.
enum HostReach: Hashable, Sendable { case reachable, behindJump, offline, unknown }

/// What a host is made of, as Add Host and Edit Host send it: everything but its id and what Core learns by itself.
struct HostFields: Hashable, Sendable {
    var name = ""
    var group = ""
    var user = ""
    var hostname = ""
    var port = HostAddress.defaultPort
    var auth = HostAuth.agent
    var jumpHostID: String?
    var forwards: [HostForward] = []
    var options: [HostOption] = []
    var projects: [String] = []
    var notes = ""
    /// What it runs, as a hint for its mark ("linux", "macos", "windows", "raspberry-pi"; Core may hold others, like
    /// "ubuntu"); empty when unknown. Set in Edit Host's Advanced until it is detected.
    var os = ""
}

/// What a save does to a host's saved password: leaves it, sets it, or clears it. The password itself is never kept
/// anywhere but the open sheet, never logged, and never part of an ssh command.
enum PasswordChange: Equatable, Sendable {
    case keep
    case set(String)
    case clear
}

/// One host, as every screen shows it (Core's `hosts`, plus its reachability).
struct HostItem: Identifiable, Hashable, Sendable {
    let id: String
    var fields: HostFields
    var lastConnectedAt: Date?
    var reach: HostReach = .unknown
    var checkedAt: Date?
    /// A password is saved for it (Core keeps it encrypted and never sends it back).
    var hasPassword = false

    var name: String { fields.name }
    var group: String { fields.group }
    /// What the host runs, as a hint for its mark ("ubuntu", "macos").
    var os: String? { fields.os.isEmpty ? nil : fields.os }
}

/// A key kept in Ainkrad: its private half is encrypted on Core and sent to a machine only while connected.
struct SshKeyItem: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var type: String
    var publicKey: String
    var fingerprint: String
    /// How many hosts sign in with it.
    var usedBy: Int
}

/// One past or running connection to a host (a row of Core's connection history); `id` is its terminal's.
struct HostSession: Identifiable, Hashable, Sendable {
    let id: String
    var machineName: String
    var startedAt: Date
    /// How long it ran; nil while it runs.
    var duration: TimeInterval?
    var running: Bool
}

/// Every word Hosts says about a host, in one place: its address, how it signs in, its state, its mark.
enum HostWords {
    /// "deploy@web-1.harbor.dev", with ":2222" only when the port isn't 22: what you'd type after ssh.
    static func target(_ f: HostFields) -> String {
        guard f.port != HostAddress.defaultPort else { return login(f, bracketed: false) }
        return "\(login(f, bracketed: true)):\(f.port)"
    }

    /// An IPv6 address in brackets, where a port follows it (`[2001:db8::1]:2200`); any other host as it is.
    static func bracketed(_ host: String) -> String { host.contains(":") ? "[\(host)]" : host }

    /// "user@host", the host bracketed when asked (a port or a jump follows).
    private static func login(_ f: HostFields, bracketed: Bool) -> String {
        let host = bracketed ? Self.bracketed(f.hostname) : f.hostname
        return f.user.isEmpty ? host : "\(f.user)@\(host)"
    }

    /// "ubuntu@10.0.4.12:22", the port always: the page header's exact address.
    static func fullTarget(_ f: HostFields) -> String { "\(login(f, bracketed: true)):\(f.port)" }

    /// The jump hosts as ssh takes them (`-J`, `ProxyJump`): the hop reached first first. `jumps` is nearest the target
    /// first, as Core keeps the chain (each hop names the next one out), so it is read backwards.
    static func jumpList(_ jumps: [HostFields]) -> String { jumps.reversed().map(target).joined(separator: ",") }

    /// The command a person could paste: `ssh -J ubuntu@bastion.lab -p 2222 -L 5433:localhost:5432 deploy@web-3`. A
    /// stored key can't be pasted, so it is left out.
    static func command(_ f: HostFields, jumps: [HostFields]) -> String {
        var parts = ["ssh"]
        if !jumps.isEmpty { parts += ["-J", jumpList(jumps)] }
        if f.port != HostAddress.defaultPort { parts += ["-p", "\(f.port)"] }
        for forward in f.forwards {
            parts += ["-L", "\(forward.localPort):\(bracketed(forward.remoteHost)):\(forward.remotePort)"]
        }
        for option in f.options { parts += ["-o", "\(option.name)=\(option.value)"] }
        parts.append(login(f, bracketed: false))
        return parts.joined(separator: " ")
    }

    /// A tile's key chip: "Key: harbor-deploy", "Machine’s keys", "Password" or "Password · saved".
    static func keyChip(_ auth: HostAuth, keys: [SshKeyItem], savedPassword: Bool = false) -> String {
        switch auth {
        case .agent: "Machine’s keys"
        case .password: savedPassword ? "Password · saved" : "Password"
        case .key(let id): "Key: \(keys.first { $0.id == id }?.name ?? "removed")"
        }
    }

    /// The page's "Signs in with": "This machine's keys and agent", "Key in Ainkrad · harbor-deploy".
    static func signsIn(_ auth: HostAuth, keys: [SshKeyItem], savedPassword: Bool = false) -> String {
        switch auth {
        case .agent: "This machine’s keys and agent"
        case .password: savedPassword ? "Password · saved" : "Password at the prompt"
        case .key(let id): "Key in Ainkrad · \(keys.first { $0.id == id }?.name ?? "removed")"
        }
    }

    /// The state's word and tone, always together.
    static func reach(_ reach: HostReach) -> (word: String, tone: Tone) {
        switch reach {
        case .reachable: ("Reachable", .neutral)
        case .behindJump: ("Via jump host", .neutral)
        case .offline: ("Offline", .caution)
        case .unknown: ("Not checked yet", .neutral)
        }
    }

    /// "2 h ago", "Yesterday", or "Never".
    static func lastConnected(_ date: Date?, now: Date) -> String {
        date.map { RelativeAge.ago($0, now: now) } ?? "Never"
    }

    /// "1 host", "4 hosts".
    static func hosts(_ n: Int) -> String { n == 1 ? "1 host" : "\(n) hosts" }

    /// The header's line: "9 hosts · 3 groups", or what the app is for while there are none.
    static func summary(_ hosts: [HostItem]) -> String {
        guard !hosts.isEmpty else { return "Places you SSH into" }
        let groups = Set(hosts.map(\.group)).count
        return groups == 1 ? Self.hosts(hosts.count) : "\(Self.hosts(hosts.count)) · \(groups) groups"
    }

    /// A key name Core takes (1 to 64 letters, digits, `.`, `_`, `-` and `@`, not starting with `-`), made from any
    /// text: spaces become `-`, other characters are left out, no `-` at either end; nil when nothing is left.
    static func keyName(_ text: String) -> String? {
        let kept = text.unicodeScalars.compactMap { c -> Character? in
            if CharacterSet.whitespaces.contains(c) { return "-" }
            return c.isASCII && (CharacterSet.alphanumerics.contains(c) || "._@-".unicodeScalars.contains(c))
                ? Character(c) : nil
        }
        var name = Substring(String(kept).drop { $0 == "-" }.prefix(keyNameMost))
        while name.hasSuffix("-") { name = name.dropLast() }
        return name.isEmpty ? nil : String(name)
    }

    static let keyNameMost = 64

    /// Edit Host's System choices, as the `os` value each saves ("" is Other: unknown).
    static let osChoices: [(title: String, value: String)] = [
        ("Linux", "linux"), ("macOS", "macos"), ("Windows", "windows"), ("Raspberry Pi", "raspberry-pi"), ("Other", ""),
    ]

    /// The choice an `os` value shows as: its mark decides the Mac, Pi and Windows; a Linux name ("ubuntu") reads as
    /// Linux; anything else (freebsd, nothing) is Other.
    static func osChoice(_ os: String) -> String {
        switch symbol(os: os) {
        case "laptopcomputer": return "macos"
        case "cpu": return "raspberry-pi"
        case "pc": return "windows"
        default:
            let words = Set(os.lowercased().split { !$0.isLetter }.map(String.init))
            return words.isDisjoint(with: linuxWords) ? "" : "linux"
        }
    }

    /// The words an `os` value names a Linux with.
    private static let linuxWords: Set<String> = [
        "linux", "ubuntu", "debian", "fedora", "centos", "rhel", "redhat", "alpine", "arch", "suse", "opensuse",
        "rocky", "almalinux", "amazon", "gentoo", "nixos", "mint", "kali", "manjaro",
    ]

    /// A mark for what the host runs: SF Symbols have no distro marks, so a system's kind of computer stands in.
    static func symbol(os: String?) -> String {
        // Whole words, so "alpine" isn't a Raspberry Pi.
        let words = Set((os ?? "").lowercased().split { !$0.isLetter }.map(String.init))
        if words.contains(where: { $0.hasPrefix("mac") }) { return "laptopcomputer" }
        if !words.isDisjoint(with: ["raspbian", "raspberry", "pi"]) { return "cpu" }
        if words.contains("windows") { return "pc" }
        return "server.rack"
    }
}
