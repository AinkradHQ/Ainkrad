import AinkradKit
import AinkradUI
import Foundation
import SwiftUI

/// Where a terminal's shell started: the machine's home folder, one repo of a project, or an AI Session's worktree.
enum TerminalFolder: Equatable, Hashable, Sendable {
    case home
    case project(id: String, name: String, repo: String?)
    case session(id: String, title: String, repo: String?)

    /// "~", "Harbor app / harbor-web", "AI Session: Fix the login redirect".
    var label: String {
        switch self {
        case .home: "~"
        case .project(_, let name, let repo): repo.map { "\(name) / \($0)" } ?? name
        case .session(_, let title, _): "AI Session: \(title)"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .project: Route.projects.symbol
        case .session: Route.sessions.symbol
        }
    }

    var sessionID: String? {
        if case .session(let id, _, _) = self { return id }
        return nil
    }

    /// The repo it opened in, for a project or an AI Session.
    var repo: String? {
        switch self {
        case .home: nil
        case .project(_, _, let repo), .session(_, _, let repo): repo
        }
    }
}

/// A terminal's state as Core keeps it.
enum TerminalState: Equatable, Sendable {
    case running
    case ended(TerminalExit)
    /// Its machine lost the link; the terminal comes back if the machine reconnects without restarting.
    case machineOffline

    var isRunning: Bool { self == .running }
    var isEnded: Bool { if case .ended = self { true } else { false } }
}

/// One terminal, as every list shows it (the `terminals` table). Its live last line and usage stay in
/// `TerminalLines`, read only where shown, so a printing terminal doesn't rebuild every row.
struct TerminalItem: Identifiable, Equatable, Sendable {
    let id: String
    var machineID: String
    var title: String
    var folder: TerminalFolder
    var branch: String?
    var state: TerminalState
    /// Why it couldn't start, for a person.
    var error: String?
    /// Idle and unwatched: Core closes it at this time unless someone uses it.
    var closesAt: Date? = nil
    /// Its folder on the machine, absolute, once the machine opened it.
    var path: String? = nil
    var startedAt: Date
}

extension TerminalItem {
    /// What a bell says, in a notification and in Focus's toast: "harbor-web rang · ✓ 54 tests passed".
    func bellWords(_ lastLine: String) -> String { lastLine.isEmpty ? "\(title) rang" : "\(title) rang · \(lastLine)" }
}

/// A terminal rang its bell where no one looks at it: a notification says so.
struct TerminalBell: Equatable, Sendable {
    let id: String
    /// "harbor-web rang · ✓ 54 tests passed".
    let words: String
}

/// What a running terminal's row says about it: "Active now · CPU 12% · 340 MB".
enum TerminalUsageWords {
    /// Empty until its machine says anything.
    static func of(_ usage: TerminalUsage?, now: Date) -> String {
        guard let usage else { return "" }
        var parts: [String] = []
        if let at = usage.activeAt { parts.append(activity(at, now: now)) }
        if let cpu = usage.cpu { parts.append("CPU \(cpu)%") }
        if let mb = usage.memoryMB { parts.append(memory(mb)) }
        return parts.joined(separator: " · ")
    }

    /// "Active now" within a minute of its last output, then "Quiet for 12 min", "Quiet for 3 h", "Quiet for 2 d".
    static func activity(_ at: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(at) / 60)
        guard minutes >= 1 else { return "Active now" }
        let span = minutes < 60 ? "\(minutes) min" : minutes < 1440 ? "\(minutes / 60) h" : "\(minutes / 1440) d"
        return "Quiet for \(span)"
    }

    /// "340 MB", "1.2 GB", "<1 MB".
    static func memory(_ mb: Int) -> String {
        if mb < 1 { return "<1 MB" }
        return mb < 1024 ? "\(mb) MB" : String(format: "%.1f GB", Double(mb) / 1024)
    }
}

/// A machine as the terminals list groups by it.
struct TerminalMachine: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var online: Bool
    var isMac: Bool
    var lastSeen: Date?

    var symbol: String { isMac ? "laptopcomputer" : "server.rack" }

    init(_ runner: Runner) {
        id = runner.id
        name = runner.name
        online = runner.online
        isMac = runner.platform.hasPrefix("macos")
        lastSeen = runner.lastSeenAt
    }

    init(id: String, name: String, online: Bool, isMac: Bool) {
        self.id = id
        self.name = name
        self.online = online
        self.isMac = isMac
    }
}

/// How a state looks in a row, the rail and the header: a square (never a circle) and words, always both.
struct TerminalLook: Equatable {
    enum Tone: Equatable { case live, quiet, amber, bell, offline }
    let tone: Tone
    let word: String

    var color: Color {
        switch tone {
        case .live, .bell: GlassInk.live
        case .quiet, .offline: GlassInk.tertiary
        case .amber: GlassInk.amber
        }
    }

    /// The tone `StateBadge` and `StatusDot` take, as the other apps show state.
    var badgeTone: AinkradUI.Tone {
        switch tone {
        case .live, .bell: .accent
        case .amber: .caution
        case .quiet, .offline: .neutral
        }
    }

    /// The words' colour: amber and a bell stand out, the rest stay quiet.
    var ink: Color {
        switch tone {
        case .amber: GlassInk.amberInk
        case .bell: GlassInk.primary
        default: GlassInk.secondary
        }
    }

    /// The state's words, most telling first: Ended, then Paused, then a bell, then Running or Machine offline. A bell
    /// never hides that a terminal ended or is paused.
    static func of(_ t: TerminalItem, bell: Date? = nil, paused: Bool = false, now: Date = .now) -> TerminalLook {
        if case .ended(let how) = t.state { return ended(how) }
        if t.state.isRunning, paused { return TerminalLook(tone: .amber, word: "Paused") }
        if let bell { return TerminalLook(tone: .bell, word: "Bell rang · \(RelativeAge.ago(bell, now: now))") }
        return t.state.isRunning
            ? TerminalLook(tone: .live, word: "Running") : TerminalLook(tone: .offline, word: "Machine offline")
    }
}

extension TerminalLook {
    /// "Ended · exit 0", an exit other than 0 or a signal in amber, "Ended · machine restarted".
    static func ended(_ how: TerminalExit) -> TerminalLook {
        if let signal = how.signal { return TerminalLook(tone: .amber, word: "Ended · signal \(signal)") }
        if let code = how.code { return TerminalLook(tone: code == 0 ? .quiet : .amber, word: "Ended · exit \(code)") }
        switch how.reason {
        case "machine_restarted": return TerminalLook(tone: .quiet, word: "Ended · machine restarted")
        case "machine_removed": return TerminalLook(tone: .quiet, word: "Ended · machine removed")
        case "idle": return TerminalLook(tone: .quiet, word: "Ended · closed after a day unused")
        case "ended": return TerminalLook(tone: .quiet, word: "Ended from another device")
        case "failed": return TerminalLook(tone: .amber, word: "Couldn't start")
        default: return TerminalLook(tone: .quiet, word: "Ended")
        }
    }
}

/// The list's rules: groups by machine, finding, and the header's counts.
enum TerminalList {
    struct Group: Identifiable, Equatable {
        let machine: TerminalMachine
        let terminals: [TerminalItem]
        var id: String { machine.id }
    }

    /// Terminals grouped under their machines, in the machines' order, oldest first inside each (so ⌘1…⌘9 stay put).
    /// Only matches of `query` (name, last line, folder or machine); a machine with none is left out. `lastLine` is
    /// asked only while there is a query.
    static func groups(
        _ terminals: [TerminalItem], machines: [TerminalMachine], query: String = "",
        lastLine: (String) -> String = { _ in "" }
    ) -> [Group] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return machines.compactMap { machine in
            let own = terminals.filter { t in
                t.machineID == machine.id
                    && (q.isEmpty
                        || [t.title, lastLine(t.id), t.folder.label, machine.name].joined(separator: " ")
                            .lowercased().contains(q))
            }
            return own.isEmpty ? nil : Group(machine: machine, terminals: own.sorted { $0.startedAt < $1.startedAt })
        }
    }

    /// "studio-mac, lab-box or build-box": the machines a shell can open on.
    static func either(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " or " + (names.last ?? "")
    }

    /// The empty list's line: it names only machines a shell can open on now.
    static func emptyLine(_ machines: [TerminalMachine]) -> String {
        let online = machines.filter(\.online).map(\.name)
        let keeps = "It keeps running when you close Ainkrad, until the machine restarts."
        if online.isEmpty {
            return machines.isEmpty
                ? "Add a machine in Machines to open a shell on it."
                : "Your machines are offline. A shell opens on one once it’s back. \(keeps)"
        }
        return "Open a shell on \(either(online)). \(keeps)"
    }

    /// Every terminal in list order: what ↑ ↓, ⌘1…⌘9 and ⌃Tab walk.
    static func order(_ groups: [Group]) -> [TerminalItem] { groups.flatMap(\.terminals) }

    /// "7 terminals · 6 running · 3 of 3 machines online", or what the app is for while there are none.
    static func summary(_ terminals: [TerminalItem], machines: [TerminalMachine]) -> String {
        guard !terminals.isEmpty else { return "A shell on any of your machines" }
        let running = terminals.count { $0.state.isRunning }
        let noun = terminals.count == 1 ? "terminal" : "terminals"
        let machineNoun = machines.count == 1 ? "machine" : "machines"
        return "\(terminals.count) \(noun) · \(running) running · \(machines.count { $0.online }) of \(machines.count) "
            + "\(machineNoun) online"
    }
}

/// Core closes an idle, unwatched terminal at `closes_at` unless someone uses it.
enum TerminalIdle {
    /// "Closes in 1 h unless you use it", "Closes in 12 min unless you use it".
    static func words(_ closes: Date, now: Date) -> String {
        let minutes = max(1, Int(closes.timeIntervalSince(now) / 60))
        return "Closes in \(minutes >= 60 ? "\(minutes / 60) h" : "\(minutes) min") unless you use it"
    }
}
