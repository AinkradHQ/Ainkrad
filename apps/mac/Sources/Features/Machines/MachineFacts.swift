import AinkradKit
import Foundation

typealias Device = Components.Schemas.Device
typealias SessionState = Components.Schemas.SessionState

/// What a machine's computer is, read from its platform ("linux-x86_64", "macos-arm64", "linux-aarch64"): the map draws
/// its tile, the facts name it.
enum MachineKind: Equatable {
    case server, mac, board

    /// An arm Linux machine is a small board only when it is small: an arm64 cloud server with 24 GB read
    /// "Small board" (2026-12-25 walk). Without a memory figure (an older machine), arm still means a board.
    init(platform: String, memoryMb: Int? = nil) {
        let parts = platform.lowercased().split(separator: "-")
        let arm = parts.dropFirst().first.map { $0 == "aarch64" || $0 == "arm64" || $0.hasPrefix("armv") } ?? false
        if parts.first == "macos" {
            self = .mac
        } else if arm, (memoryMb ?? 0) < 8192 {
            self = .board
        } else {
            self = .server
        }
    }

    var word: String {
        switch self {
        case .server: "Server"
        case .mac: "Mac"
        case .board: "Small board"
        }
    }

    var symbol: String {
        switch self {
        case .server: "server.rack"
        case .mac: "macmini"
        case .board: "cpu"
        }
    }
}

/// A machine's slots: which AI Sessions hold one now, and how many are free. Only an online machine runs anything.
struct SlotCount: Equatable {
    /// The sessions holding a slot, working ones first, then the ones that ask.
    let running: [Session]
    /// How many it runs at once; nil until its first hello says so.
    let total: Int?
    /// Sessions done with their turn, ready for a next prompt: they hold no slot and don't need you. For an offline
    /// machine, every session that waits for it to come back.
    let ready: [Session]

    var busy: Int { running.count }
    var free: Int? { total.map { max(0, $0 - busy) } }

    /// One entry per slot light: a session, or nil for a free slot. Without a total, one light per running session.
    var lights: [Session?] {
        let count = max(total ?? busy, busy)
        return (0..<count).map { $0 < running.count ? running[$0] : nil }
    }
}

extension Components.Schemas.AgentInfo {
    /// Not ready, and its machine can install it: an offer (the page's Install), not a problem to fix (2026-12-25 walk).
    var missing: Bool { !ready && installable == true }
    /// Not on its machine at all, as the machine says it ("Not installed on this machine."). An install of ours that
    /// still fails says why instead, so its button runs the install again.
    var notInstalled: Bool { (error ?? "").hasPrefix("Not installed") }
    /// Its machine is still checking it, just after starting: pending, not a problem.
    var checking: Bool { !ready && error == "Checking…" }
}

/// The words and rules of Machines, kept out of the views so they can be tested.
enum MachineFacts {
    /// "Online", "Offline · last seen 2 h ago", or "Offline · not seen yet" for a machine that never said hello.
    static func stateWord(_ runner: Runner, now: Date = .now) -> String {
        presence(online: runner.online, lastSeen: runner.lastSeenAt, now: now)
    }

    /// A machine's presence in words, the same in Machines, Terminals' headings and the New Terminal sheet.
    static func presence(online: Bool, lastSeen: Date?, now: Date = .now) -> String {
        if online { return "Online" }
        guard let lastSeen else { return "Offline · not seen yet" }
        return "Offline · last seen \(ago(lastSeen, now: now))"
    }

    /// "now", "4 min ago", "2 h ago", "3 days ago". Within 12 hours the words are the AI Sessions rows' own
    /// (`SessionRow.ago`) with "ago"; past that, whole days, where the rows say "Yesterday" and a date.
    static func ago(_ date: Date, now: Date = .now) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        switch s {
        case ..<(3600 * 12):
            let short = SessionRow.ago(date, now: now)
            return short == "now" ? short : "\(short) ago"
        case ..<86_400: return "\(s / 3600) h ago"
        default:
            let days = s / 86_400
            return days == 1 ? "1 day ago" : "\(days) days ago"
        }
    }

    /// The machine's slots from the sessions that run on it. Archived and finished sessions don't count.
    static func slots(_ runner: Runner, sessions: [Session]) -> SlotCount {
        let mine = sessions.filter { $0.runnerId == runner.id && $0.archived != true }
        let running =
            runner.online
            ? mine.filter(\.state.isBusy).sorted { rank($0.state) < rank($1.state) }
            : []
        return SlotCount(
            running: running, total: runner.slots,
            ready: runner.online
                // Done with their turn, or cut off mid-turn by a restart: neither holds a slot, both wait for a prompt.
                ? mine.filter { $0.state == .waiting || $0.state == .interrupted }
                // Offline, every session that isn't over waits for it to come back.
                : mine.filter { $0.state != .ended && $0.state != .failed })
    }

    private static func rank(_ state: SessionState) -> Int {
        switch state {
        case .working, .starting: 0
        case .asking: 1
        default: 2
        }
    }

    /// "3 of 4 busy · 1 needs you · 2 to review", "2 busy" before the machine says its slot count, or what waits for an
    /// offline one. Only a session that asks needs you; a ready one is just idle.
    /// `short` (a map node, beside its lights): the amber light and the live line already say who needs you.
    static func busyLine(_ runner: Runner, slots: SlotCount, short: Bool = false) -> String {
        guard runner.online else {
            let n = slots.ready.count
            return n == 0 ? "Nothing waiting" : "\(plural(n, "AI Session")) wait\(n == 1 ? "s" : "") until it is back"
        }
        let busy = slots.total.map { "\(slots.busy) of \($0) busy" } ?? "\(slots.busy) busy"
        let asking = short ? 0 : slots.running.count { $0.state == .asking }
        return
            ([busy] + [asking > 0 ? "\(asking) need\(asking == 1 ? "s" : "") you" : nil]
            // "to review", as the Now list groups them: beside "0 of 4 busy", "5 ready" read as free slots.
            + [slots.ready.isEmpty ? nil : "\(slots.ready.count) to review"]).compactMap { $0 }.joined(separator: " · ")
    }

    /// The map's order: online machines first, then by name.
    static func sorted(_ runners: [Runner]) -> [Runner] {
        runners.sorted {
            $0.online != $1.online ? $0.online : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Whether the search finds a machine: by name, system or agent.
    static func matches(_ runner: Runner, _ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        let text = ([runner.name, platformLine(runner.platform)] + runner.agents.map(\.name)).joined(separator: " ")
        return text.localizedCaseInsensitiveContains(q)
    }

    /// "Linux · x86_64", "macOS · Apple silicon".
    static func platformLine(_ platform: String) -> String {
        let (os, arch) = system(platform)
        return arch.isEmpty ? os : "\(os) · \(arch)"
    }

    static func system(_ platform: String) -> (os: String, arch: String) {
        let parts = platform.split(separator: "-", maxSplits: 1).map(String.init)
        let os = parts.first ?? platform
        let arch = parts.count > 1 ? parts[1] : ""
        let name = ["linux": "Linux", "macos": "macOS", "ios": "iOS", "windows": "Windows"][os.lowercased()] ?? os
        return (name, os.lowercased() == "macos" && arch == "arm64" ? "Apple silicon" : arch)
    }

    /// A device can be revoked from here unless it is this Mac (that signs out in Settings). Machines are removed from
    /// their own page instead, so only apps show Revoke.
    static func canRevoke(_ device: Device, me: String?) -> Bool {
        // Until `/me` answers, any app could be this Mac: no Revoke.
        guard let me else { return false }
        return device.kind == .app && device.id != me
    }

    /// What a session's slot light says: its state in a word.
    static func stateWord(_ state: SessionState) -> String {
        switch state {
        case .working: "Working"
        case .starting: "Starting"
        case .asking: "Needs you"
        case .waiting: "Ready"
        case .interrupted: "Interrupted"
        case .ended: "Ended"
        case .failed: "Failed"
        }
    }

    /// Why an agent can't start, as a chip or a line says it: no trailing full stop.
    static func reason(_ agent: Components.Schemas.AgentInfo) -> String {
        var text = (agent.error ?? "Not ready").trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix(".") { text.removeLast() }
        return text.isEmpty ? "Not ready" : text
    }

    /// The reason's first sentence, for a chip: a long error ran past the node's edge (2026-12-26 live pass). The whole
    /// reason stays in the chip's help and on the machine page.
    static func shortReason(_ agent: Components.Schemas.AgentInfo) -> String {
        let text = reason(agent)
        return text.range(of: ". ").map { String(text[..<$0.lowerBound]) } ?? text
    }

    /// Whether the agent can't start a session for want of an account: it needs one and Core holds none. Machines
    /// never use a login of their own.
    static func needsAccount(_ agent: Components.Schemas.AgentInfo, accounts: [LoginAccount]) -> Bool {
        agent.needsLogin == true && LoginAccount.of(agent.id, in: accounts).isEmpty
    }

    /// A machine's agents as Machines shows them: one that needs an account Core doesn't hold, or whose accounts are
    /// all limited, can't start (Core refuses it), so it isn't ready, whatever the machine says. One rule for chips,
    /// rows, counts and the header.
    static func agents(_ runner: Runner, accounts: [LoginAccount]) -> [Components.Schemas.AgentInfo] {
        runner.agents.map { agent in
            guard agent.ready, agent.needsLogin == true else { return agent }
            let mine = LoginAccount.of(agent.id, in: accounts)
            guard mine.isEmpty || LoginAccount.inUse(mine) == nil else { return agent }
            var waiting = agent
            waiting.ready = false
            waiting.error = mine.isEmpty ? "No account in Core" : "Core's accounts are all limited"
            return waiting
        }
    }

    /// Which of Core's accounts a ready agent's sessions use: "Uses Core's account", "Uses Core's 2 accounts",
    /// "Core's accounts are all limited", or "No account needed".
    static func accountLine(_ agent: Components.Schemas.AgentInfo, accounts: [LoginAccount]) -> String {
        let mine = LoginAccount.of(agent.id, in: accounts)
        guard !mine.isEmpty else { return "No account needed" }
        guard LoginAccount.inUse(mine) != nil else { return "Core's accounts are all limited" }
        return mine.count == 1 ? "Uses Core's account" : "Uses Core's \(mine.count) accounts"
    }

    static func plural(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }

    /// A machine's memory for people, like "1 GB" or "16 GB"; nil when an older machine didn't say.
    static func memory(_ runner: Runner) -> String? {
        runner.memoryMb.map { "\(max(1, Int((Double($0) / 1024).rounded()))) GB" }
    }

    /// What the machine has left right now, like "0.6 GB" or "5 GB", while it is online and says so.
    static func freeMemory(_ runner: Runner) -> String? {
        guard runner.online, let mb = runner.freeMemoryMb else { return nil }
        let gb = Double(mb) / 1024
        return gb < 2 ? String(format: "%.1f GB", gb) : "\(Int(gb.rounded())) GB"
    }

    /// "Low on memory: 0.6 GB free", while the machine itself says it is short of memory.
    static func shortOfMemory(_ runner: Runner) -> String? {
        guard runner.online, runner.lowMemory == true else { return nil }
        return "Low on memory" + (freeMemory(runner).map { ": \($0) free" } ?? "")
    }

    /// Under 2 GB (the runner's `SMALL_MEMORY_MB`) AI Sessions crawl: a 1 GB server swapped for 12 minutes.
    static func lowMemory(_ runner: Runner) -> Bool { runner.memoryMb.map { $0 < 2048 } ?? false }

    /// How many AI Sessions a machine's memory carries at once, at about 4 GB each (an agent and what it builds); nil
    /// when an older machine didn't say its memory.
    static func comfortable(_ runner: Runner) -> Int? { runner.memoryMb.map { max(1, $0 / 4096) } }

    /// The machine looked for GitHub's `gh` and didn't find it: its AI Sessions open no pull request and read no CI.
    /// An older machine that doesn't say its tools makes no claim.
    static func lacksGh(_ runner: Runner) -> Bool { runner.tools.map { !$0.contains("gh") } ?? false }

    /// The one line that installs `gh` on a machine of this platform.
    static func installGh(_ platform: String) -> String {
        platform.hasPrefix("macos") ? "brew install gh" : "sudo apt install gh"
    }
}

/// Add Machine: a code is made, the line is copied, the machine joins, or the code runs out first.
struct JoinFlow: Equatable {
    enum Phase: Equatable {
        /// Core is making the code.
        case making
        /// The line is ready to copy.
        case ready
        /// Copied: waiting for a machine to say hello.
        case waiting
        /// A new machine joined: its id.
        case joined(String)
        /// The 10 minutes are up.
        case expired
        /// Core couldn't make a code: why.
        case failed(String)
    }

    /// Tells one sheet's flow from the next, so a late reply for a closed sheet never lands in a new one.
    let id = UUID()
    /// The machines Core knew when the sheet opened: any other one that shows up is the new one. Nil while Core's
    /// machines haven't loaded yet: the first look after they load fills it, and joins nothing.
    var known: Set<String>?
    var install: String?
    var expiresAt: Date?
    var copied = false
    var failure: String?
    var joined: String?

    init(known: Set<String>?) { self.known = known }

    func phase(now: Date = .now) -> Phase {
        if let joined { return .joined(joined) }
        if let failure { return .failed(failure) }
        guard install != nil, let expiresAt else { return .making }
        if now >= expiresAt { return .expired }
        return copied ? .waiting : .ready
    }

    /// Whole minutes the code still works, rounded up: "for another 9 min".
    func minutesLeft(now: Date = .now) -> Int {
        guard let expiresAt else { return 0 }
        return max(0, Int((expiresAt.timeIntervalSince(now) / 60).rounded(.up)))
    }

    /// Looks at the machines now listed: the first one not known before is the one that joined. A machine that joins
    /// just after the code ran out still counts: the code was claimed in time.
    /// Returns true when this look found the new machine.
    @discardableResult
    mutating func notice(_ runners: [Runner], loaded: Bool = true) -> Bool {
        guard joined == nil, loaded else { return false }
        guard let known else {
            self.known = Set(runners.map(\.id))
            return false
        }
        guard install != nil else { return false }
        joined = runners.first { !known.contains($0.id) }?.id
        return joined != nil
    }

    /// A fresh code: the old line stops working, the copy has to be made again.
    mutating func reset() {
        install = nil
        expiresAt = nil
        copied = false
        failure = nil
    }
}
