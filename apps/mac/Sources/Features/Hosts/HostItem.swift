import AinkradUI
import Foundation
import SwiftUI

/// How ssh signs in to a host: the machine's own keys and agent (the default), a key kept in Ainkrad, or a password
/// typed at ssh's prompt. Ainkrad never stores a password.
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

    /// "5433 → localhost:5432".
    var words: String { "\(localPort) → \(remoteHost):\(remotePort)" }
}

/// One extra `-o Name=value`, from the allow-list.
struct HostOption: Hashable, Sendable {
    var name: String
    var value: String
}

/// Whether a machine could reach the host the last time Core asked one: checked on show and on demand, never in a loop.
enum HostReach: Hashable, Sendable { case reachable, offline, unknown }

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
}

/// One host, as every screen shows it (Core's `hosts`, plus its reachability).
struct HostItem: Identifiable, Hashable, Sendable {
    let id: String
    var fields: HostFields
    /// What the host runs, as a hint for its mark ("ubuntu", "macos").
    var os: String?
    var lastConnectedAt: Date?
    var reach: HostReach = .unknown
    var checkedAt: Date?

    var name: String { fields.name }
    var group: String { fields.group }
}

/// A key kept in Ainkrad: its private half is encrypted on Core and sent to a machine only while connected.
struct SshKeyItem: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var type: String
    var publicKey: String
    var fingerprint: String
    var createdAt: Date
    /// How many hosts sign in with it.
    var usedBy: Int
}

/// One past or running connection to a host: a terminal opened for it.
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
        let address = f.user.isEmpty ? f.hostname : "\(f.user)@\(f.hostname)"
        return f.port == HostAddress.defaultPort ? address : "\(address):\(f.port)"
    }

    /// "ubuntu@10.0.4.12:22", the port always: the page header's exact address.
    static func fullTarget(_ f: HostFields) -> String {
        (f.user.isEmpty ? f.hostname : "\(f.user)@\(f.hostname)") + ":\(f.port)"
    }

    /// The command a person could paste: `ssh -J ubuntu@bastion.lab -p 2222 -L 5433:localhost:5432 deploy@web-3`. A
    /// stored key can't be pasted, so it is left out.
    static func command(_ f: HostFields, jump: HostFields?) -> String {
        var parts = ["ssh"]
        if let jump { parts += ["-J", target(jump)] }
        if f.port != HostAddress.defaultPort { parts += ["-p", "\(f.port)"] }
        for forward in f.forwards {
            parts += ["-L", "\(forward.localPort):\(forward.remoteHost):\(forward.remotePort)"]
        }
        for option in f.options { parts += ["-o", "\(option.name)=\(option.value)"] }
        parts.append(f.user.isEmpty ? f.hostname : "\(f.user)@\(f.hostname)")
        return parts.joined(separator: " ")
    }

    /// A tile's key chip: "Key: harbor-deploy", "Agent" or "Password".
    static func keyChip(_ auth: HostAuth, keys: [SshKeyItem]) -> String {
        switch auth {
        case .agent: "Agent"
        case .password: "Password"
        case .key(let id): "Key: \(keys.first { $0.id == id }?.name ?? "removed")"
        }
    }

    /// The page's "Signs in with": "This machine's keys and agent", "Key in Ainkrad · harbor-deploy".
    static func signsIn(_ auth: HostAuth, keys: [SshKeyItem]) -> String {
        switch auth {
        case .agent: "This machine’s keys and agent"
        case .password: "Password at the prompt"
        case .key(let id): "Key in Ainkrad · \(keys.first { $0.id == id }?.name ?? "removed")"
        }
    }

    /// The state's word and tone, always together.
    static func reach(_ reach: HostReach) -> (word: String, tone: Tone) {
        switch reach {
        case .reachable: ("Reachable", .neutral)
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
        return "\(Self.hosts(hosts.count)) · \(groups == 1 ? "1 group" : "\(groups) groups")"
    }

    /// A mark for what the host runs: SF Symbols have no distro marks, so a system's kind of computer stands in.
    static func symbol(os: String?) -> String {
        switch os?.lowercased() ?? "" {
        case let s where s.hasPrefix("mac"): "laptopcomputer"
        case let s where s.contains("raspbian") || s.contains("pi"): "cpu"
        case let s where s.contains("windows"): "pc"
        default: "server.rack"
        }
    }

    /// "Mon 09:20", the start of a session in Recent.
    static func started(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    /// "46 min", "2 h 5 min".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(seconds / 60))
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h" + (minutes % 60 == 0 ? "" : " \(minutes % 60) min")
    }
}
