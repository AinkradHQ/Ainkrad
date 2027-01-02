import AinkradKit
import AinkradUI
import Foundation
import SwiftUI

/// One preference this Mac keeps: its key and the value it has until set. The one place both are written; views bind
/// with `@AppStorage(pref)`, models read it from the defaults they were given (`read`), so tests pass their own.
struct Pref<Value: Sendable>: Sendable {
    let key: String
    let initial: Value
}

extension Pref where Value == Bool {
    func read(_ defaults: UserDefaults) -> Bool { defaults.object(forKey: key) as? Bool ?? initial }
}

extension Pref where Value == Int {
    func read(_ defaults: UserDefaults) -> Int { defaults.object(forKey: key) as? Int ?? initial }
}

extension Pref where Value == String {
    func read(_ defaults: UserDefaults) -> String { defaults.string(forKey: key) ?? initial }
}

extension Pref where Value: RawRepresentable, Value.RawValue == String {
    func read(_ defaults: UserDefaults) -> Value { defaults.string(forKey: key).flatMap(Value.init) ?? initial }
}

extension AppStorage {
    init(_ pref: Pref<Value>) where Value == Bool { self.init(wrappedValue: pref.initial, pref.key) }
    init(_ pref: Pref<Value>) where Value == Int { self.init(wrappedValue: pref.initial, pref.key) }
    init(_ pref: Pref<Value>) where Value == String { self.init(wrappedValue: pref.initial, pref.key) }
    init(_ pref: Pref<Value>) where Value == Double { self.init(wrappedValue: pref.initial, pref.key) }
    init(_ pref: Pref<Value>) where Value: RawRepresentable, Value.RawValue == String {
        self.init(wrappedValue: pref.initial, pref.key)
    }
}

/// What Settings keep on this Mac (Ahmed, 2026-12-14, the plan's "Where each setting lives"), each as a `Pref`, and the
/// small rules that read them where they apply.
enum Prefs {
    // MARK: General

    /// Notifications and machine alerts: one switch per kind.
    enum Alert: String, CaseIterable, Sendable {
        case needsYou, finished, failed, checksFailed, decisionWaits, machineOffline, agentLoggedOut, coreUpdated

        /// Every kind starts on, except an agent logging out (the mockup's seed).
        var pref: Pref<Bool> { Pref(key: "mac.alerts.\(rawValue)", initial: self != .agentLoggedOut) }
        func isOn(_ defaults: UserDefaults) -> Bool { pref.read(defaults) }
    }

    /// Quitting asks "Quit Ainkrad?" first (its "Don't ask again" turns this off).
    static let confirmQuit = Pref(key: "mac.general.confirmQuit", initial: true)

    // MARK: AI Sessions

    static let agent = Pref(key: "mac.sessions.agent", initial: "claude")
    static let model = Pref(key: "mac.sessions.model", initial: ModelChoice.standard)
    static let mode = Pref(key: "mac.sessions.mode", initial: ModeChoice.manual)
    /// A machine by id; "" is any free machine.
    static let sessionMachine = Pref(key: "mac.sessions.machine", initial: "")
    static let sendKey = Pref(key: "mac.sessions.send", initial: CoreSendKey.return)
    static let keepDraft = Pref(key: "mac.sessions.keepDraft", initial: true)
    static let showUsage = Pref(key: "mac.sessions.showUsage", initial: true)
    /// Opening an AI Session hides the list: only the conversation (Settings → AI Sessions → Opening an AI Session).
    static let sessionsStartInFocus = Pref(key: "mac.sessions.startInFocus", initial: true)
    /// An agent's account for new sessions: "" is Auto, else a login id (contracts C6, `login_id`).
    static func account(_ agent: String) -> Pref<String> { Pref(key: "mac.sessions.account.\(agent)", initial: "") }
    /// An agent's own model and mode for new sessions, by its id, when its machines report them; "" is its default.
    static func agentModel(_ agent: String) -> Pref<String> {
        Pref(key: "mac.sessions.agentModel.\(agent)", initial: "")
    }
    static func agentMode(_ agent: String) -> Pref<String> { Pref(key: "mac.sessions.agentMode.\(agent)", initial: "") }

    // MARK: Projects

    static let baseBranch = Pref(key: "mac.projects.base", initial: "main")
    static let branchPrefix = Pref(key: "mac.projects.prefix", initial: "")
    static let prDraft = Pref(key: "mac.projects.prDraft", initial: true)
    /// Who is asked to review, as typed ("@team, alice").
    static let reviewers = Pref(key: "mac.projects.reviewers", initial: "")
    static let staleDays = Pref(key: "mac.projects.staleDays", initial: 30)
    static let offerCleanup = Pref(key: "mac.projects.offerCleanup", initial: true)
    /// The GitHub owners New Project shows, comma-separated; "" shows every owner.
    static let owners = Pref(key: "mac.projects.owners", initial: "")

    /// At most this many reviewers go with a pull request (contracts C4).
    static let mostReviewers = 15
    static let staleRange = 1...90

    /// The branch prefix to send, or nil for none (Core then names branches the way the repo does). One Core would
    /// refuse (contracts C3) is never sent: Settings say why under the field.
    static func branchPrefix(_ defaults: UserDefaults) -> String? {
        let prefix = branchPrefix.read(defaults).trimmingCharacters(in: .whitespaces)
        return prefix.isEmpty || prefixProblem(prefix) != nil ? nil : prefix
    }

    /// Why a branch prefix can't start a branch name, or nil when it can. The same rules as Core's
    /// `branch_names::prefix_ok` (`apps/core/src/branch_names.rs`), at most 40 characters.
    static func prefixProblem(_ typed: String) -> String? {
        let prefix = typed.trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty else { return nil }
        if typed.unicodeScalars.count > 40 { return "Keep it to 40 characters." }
        return startsBranch(prefix) ? nil : "Use a name git accepts for a branch, like ainkrad/."
    }

    /// Why a typed base can't be a branch name, or nil when it can (or is empty). Core's `branch_names::ok`.
    static func branchProblem(_ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        if name.unicodeScalars.count > 255 { return "Keep it to 255 characters." }
        let whole = name != "@" && !name.hasSuffix("/") && !name.hasSuffix(".") && !name.hasSuffix(".lock")
        return whole && startsBranch(name)
            ? nil : "Use a branch name git accepts, without spaces, quotes or symbols like $ ; | &."
    }

    /// Characters Core takes in no branch name: git's, the backtick, and those a shell would act on.
    private static let refusedInBranches = Set(" ~^:?*[\\`$;|&<>(){}!'\"".unicodeScalars)

    /// Zero-width and text-direction characters: they make a name read as another one.
    private static let unseen: [ClosedRange<UInt32>] = [
        0x061C...0x061C, 0x180E...0x180E, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFEFF...0xFEFF,
    ]

    private static func startsBranch(_ prefix: String) -> Bool {
        let name = prefix + "x"
        let refused =
            name.hasPrefix("-") || name.hasPrefix("/")
            || name.unicodeScalars.contains { scalar in
                scalar.properties.generalCategory == .control || scalar.properties.isWhitespace
                    || refusedInBranches.contains(scalar) || unseen.contains { $0.contains(scalar.value) }
            }
            || ["..", "@{", "//", ".lock/"].contains { name.contains($0) }
            || name.split(separator: "/", omittingEmptySubsequences: false).contains { $0.hasPrefix(".") }
        return !refused
    }

    static func staleDays(_ defaults: UserDefaults) -> Int { clampedStale(staleDays.read(defaults)) }

    /// Stale days held to the range Settings offer.
    static func clampedStale(_ days: Int) -> Int { min(max(days, staleRange.lowerBound), staleRange.upperBound) }

    // MARK: Machines

    /// Machines' first view: the map, or the list.
    static let machinesView = Pref(key: "mac.machines.view", initial: MachinesView.map)
    /// How many AI Sessions a machine may run at once (contracts C5).
    static let slotRange = 1...16
    /// Steps on the slots stepper in a row send one change, this long after the last.
    static let slotsSettle: Duration = .milliseconds(400)

    // MARK: Terminals

    static let terminalTheme = Pref(key: "mac.terminals.theme", initial: TerminalTheme.automatic)
    static let terminalFont = Pref(key: "mac.terminals.font", initial: TerminalFont.meslo)
    static let terminalSize = Pref(key: "mac.terminals.size", initial: 12)
    static let terminalCursor = Pref(key: "mac.terminals.cursor", initial: CursorShape.block)
    static let terminalBlink = Pref(key: "mac.terminals.blink", initial: true)
    /// The terminal's background as a Look in the theme's colour (Settings → Terminals → Background): Solid, as before,
    /// or see-through over the window, blurred or sharp.
    static let terminalLook = Pref(key: "mac.terminals.look", initial: SurfaceMode.solid)
    static let terminalOpacity = Pref(key: "mac.terminals.opacity", initial: 0.75)
    static let terminalBlur = Pref(key: "mac.terminals.blur", initial: 1.0)
    /// End… asks first.
    static let confirmEnd = Pref(key: "mac.terminals.confirmEnd", initial: true)
    /// A notification when a terminal you aren't looking at rings its bell.
    static let terminalBell = Pref(key: "mac.terminals.bell", initial: true)
    static let startInFocus = Pref(key: "mac.terminals.startInFocus", initial: true)
    static let hideRailOnOpen = Pref(key: "mac.terminals.hideRailOnOpen", initial: false)
    /// The rail's hidden or shown, as last chosen (⌃⌘S).
    static let railHidden = Pref(key: "mac.terminals.railHidden", initial: false)
    /// The machine ⌘T opens on: the last one used, by id.
    static let terminalMachine = Pref(key: "mac.terminals.machine", initial: "")
    static let terminalSizes = 9...32

    // MARK: Hosts

    /// The shelf's last project filter (`HostFilter.raw`).
    static let hostsFilter = Pref(key: "mac.hosts.filter", initial: "all")
    /// The machine ssh runs on: Settings' default, and the last one picked on a host's page; "" is the first online.
    static let hostsMachine = Pref(key: "mac.hosts.machine", initial: "")
    /// Ask a machine whether each host is reachable when the shelf shows (at most once a minute per host).
    static let hostsCheckOnShow = Pref(key: "mac.hosts.checkOnShow", initial: true)
    /// A host's notes go to Core this long after the typing pauses.
    static let hostsNotesSettle: Duration = .milliseconds(800)
    /// A host checked this recently isn't asked again on show.
    static let hostsCheckEvery: TimeInterval = 60

    // MARK: Lore

    /// The folder New Note and ⌘K's Create note use outside a folder, by id; "" is the top level.
    static let loreDefaultFolder = Pref(key: "mac.lore.defaultFolder", initial: "")
    /// The template the today note is made from, by id ("" or an unknown one: Core's Daily; an older title still works).
    static let loreTodayTemplate = Pref(key: "mac.lore.todayTemplate", initial: "")
    /// The first-run hint under today's note was shown once.
    static let loreHintShown = Pref(key: "mac.lore.hintShown", initial: false)
    /// Lore opens on today's note; off, on the last note open.
    static let loreOpenOnToday = Pref(key: "mac.lore.openOnToday", initial: true)
    static let loreLastNote = Pref(key: "mac.lore.lastNote", initial: "")
    /// The page's text size: small, medium or large.
    static let loreFontSize = Pref(key: "mac.lore.fontSize", initial: "medium")
    static let loreSpellCheck = Pref(key: "mac.lore.spellCheck", initial: false)
    /// The drawer stays docked beside the page.
    static let loreDrawerPinned = Pref(key: "mac.lore.drawerPinned", initial: false)
    /// A note goes to Core this long after the typing pauses.
    static let loreSaveSettle: Duration = .milliseconds(800)
    /// A save that failed is tried again this often.
    static let loreRetryEvery: Duration = .seconds(30)

    // MARK: Lock

    /// Use Touch ID on the lock screen.
    static let useTouchID = Pref(key: "mac.lock.useTouchID", initial: true)

    // MARK: Moving on

    /// Moves preferences an earlier build kept under another key or shape. Run once at launch, before any view.
    static func migrate(_ defaults: UserDefaults) {
        if let old = defaults.object(forKey: "lockUseTouchID") as? Bool {
            if defaults.object(forKey: useTouchID.key) == nil { defaults.set(old, forKey: useTouchID.key) }
            defaults.removeObject(forKey: "lockUseTouchID")
        }
        // The owners were a list; they are words now, like the reviewers.
        if let list = defaults.stringArray(forKey: owners.key) {
            defaults.set(list.joined(separator: ", "), forKey: owners.key)
        }
        // The strip isn't brought back any more: every launch starts on the desktop.
        for key in ["shell.strip", "shell.stripFocus"] { defaults.removeObject(forKey: key) }
    }
}

/// What a new AI Session starts with, as Settings → AI Sessions keeps it. Every choice is optional: an empty preset
/// changes nothing, so each start falls back as before.
struct SessionPreset: Equatable, Sendable {
    var agent: String?
    var model: ModelChoice = .standard
    var mode: ModeChoice = .manual
    /// A machine by id; nil is any free machine.
    var machine: String?
    /// The account pinned for each agent (a login id); an agent missing here is Auto: the first ready account.
    var pinned: [String: String] = [:]
    /// Each agent's own model and mode, picked from what its machines report; they come before the generic choices.
    var models: [String: String] = [:]
    var modes: [String: String] = [:]

    static func stored(_ defaults: UserDefaults = .standard) -> SessionPreset {
        let all = defaults.dictionaryRepresentation()
        func byAgent(_ prefix: String) -> [String: String] {
            Dictionary(
                all.compactMap { key, value -> (String, String)? in
                    guard key.hasPrefix(prefix), let id = value as? String, !id.isEmpty else { return nil }
                    return (String(key.dropFirst(prefix.count)), id)
                }, uniquingKeysWith: { $1 })
        }
        let machine = Prefs.sessionMachine.read(defaults)
        return SessionPreset(
            agent: Prefs.agent.read(defaults), model: Prefs.model.read(defaults), mode: Prefs.mode.read(defaults),
            machine: machine.isEmpty ? nil : machine, pinned: byAgent(Prefs.account("").key),
            models: byAgent(Prefs.agentModel("").key), modes: byAgent(Prefs.agentMode("").key))
    }
}

/// Settings' model choice, read against what an agent offers: Auto (Core picks), a fast one, or its most capable one.
enum ModelChoice: String, CaseIterable, Sendable {
    case standard, fast, best

    /// What Auto means, under its name in a menu.
    static let autoNote = "Ainkrad picks, and moves it to a stronger one when it gets stuck"

    var title: String {
        switch self {
        case .standard: "Auto"
        case .fast: "Fast"
        case .best: "Most capable"
        }
    }

    /// The agent's model this choice means, by its id; nil leaves the pick to Core.
    func pick(in models: [Components.Schemas.Choice]) -> String? {
        let words: [String] =
            switch self {
            case .standard: []
            case .fast: ["haiku", "mini", "flash", "fast", "lite"]
            case .best: ["opus", "max", "pro", "best", "high"]
            }
        // Whole words only ("gemini-2.5-flash" is fast for its "flash", never for the "mini" inside "gemini").
        return models.first { !Set(Self.tokens($0.id)).isDisjoint(with: words) }?.id
    }

    /// A model id's words, split on - . _ / and spaces, lowercased.
    static func tokens(_ id: String) -> [String] {
        id.lowercased().split { "-._/ ".contains($0) }.map(String.init)
    }
}

/// Settings' mode choice, read against the modes an agent offers: asks before each edit, edits on its own, or plans first.
enum ModeChoice: String, CaseIterable, Sendable {
    case manual, auto, plan

    var title: String {
        switch self {
        case .manual: "Manual"
        case .auto: "Auto edits"
        case .plan: "Plan"
        }
    }

    /// The agent's mode this choice means, by its id; nil keeps the agent's own first mode (asks first).
    func pick(in modes: [Components.Schemas.Choice]) -> String? {
        switch self {
        case .manual: return nil
        case .plan: return modes.first { ModeKind($0.id) == .plan }?.id
        case .auto: return modes.first { [.auto, .edit].contains(ModeKind($0.id)) }?.id
        }
    }
}

/// What a new AI Session may do without asking (Settings → AI Sessions → Permissions): each lane asks first, or is
/// allowed. Core answers an ask of an allowed kind at once (contracts C2: `allow` on `POST /sessions`).
enum PermissionLane: String, CaseIterable, Sendable {
    case read, edit, execute

    var title: String {
        switch self {
        // Reads inside the session's folder never ask (the machine answers them), so this lane is only the rest.
        case .read: "Read outside its folder"
        case .edit: "Edit files"
        case .execute: "Run commands"
        }
    }

    /// Reading starts allowed; editing and running ask first.
    var pref: Pref<Bool> { Pref(key: "mac.sessions.allow.\(rawValue)", initial: self == .read) }
    func isAllowed(_ defaults: UserDefaults) -> Bool { pref.read(defaults) }

    /// The lanes allowed, as `allow` sends them, in a fixed order.
    static func allowList(_ defaults: UserDefaults) -> [String] {
        allCases.filter { $0.isAllowed(defaults) }.map(\.rawValue)
    }
}

/// GitHub owners New Project shows (Settings → Projects): an empty list shows every owner.
enum OwnerFilter {
    static func owners(_ defaults: UserDefaults) -> [String] { parse(Prefs.owners.read(defaults)) }

    /// The owners as kept ("river-dev, harbor-labs"), each once.
    static func parse(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split { $0 == "," || $0.isWhitespace }.map(String.init)
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// The owners as kept.
    static func text(_ owners: [String]) -> String { owners.joined(separator: ", ") }

    /// An owner as typed: "@river-dev", "github.com/river-dev" or "river-dev" are the same one; nil when it isn't one.
    static func clean(_ typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "www.", "github.com/", "@"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        while text.hasSuffix("/") { text.removeLast() }
        let ok = !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return ok ? text : nil
    }

    /// The repos whose owner is one of `owners` (any case); every repo when the list is empty.
    static func filter<Repo>(_ repos: [Repo], owners: [String], fullName: (Repo) -> String) -> [Repo] {
        guard !owners.isEmpty else { return repos }
        let wanted = Set(owners.map { $0.lowercased() })
        return repos.filter { wanted.contains(fullName($0).split(separator: "/").first.map { $0.lowercased() } ?? "") }
    }
}

/// Reviewers as typed in Settings → Projects ("@team, alice"): GitHub logins or `org/team`, without the @.
enum Reviewers {
    static func stored(_ defaults: UserDefaults) -> [String] {
        Array(parse(Prefs.reviewers.read(defaults)).prefix(Prefs.mostReviewers))
    }

    static func parse(_ text: String) -> [String] {
        text.split { $0 == "," || $0.isWhitespace }
            .map { $0.hasPrefix("@") ? String($0.dropFirst()) : String($0) }
            .filter { !$0.isEmpty }
    }
}

/// Machines' first view.
enum MachinesView: String, CaseIterable, Sendable {
    case map, list
}
