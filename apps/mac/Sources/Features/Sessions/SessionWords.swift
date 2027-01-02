import AinkradKit
import Foundation

/// What one of an agent's modes does, guessed from its id: the modes and their names come from the agent, so its
/// picture, its note and what switching to it answers are read from the words in the id.
enum ModeKind: Equatable {
    case plan, bypass, auto, edit, read, manual, other

    init(_ id: String?) {
        let id = (id ?? "").lowercased()
        if id.contains("plan") {
            self = .plan
        } else if id.contains("bypass") || id.contains("full") || id.contains("yolo") {
            self = .bypass
        } else if id.contains("auto") {
            self = .auto
        } else if id.contains("accept") || id.contains("edit") || id.contains("write") {
            self = .edit
        } else if id.contains("read") {
            self = .read
        } else if id == "default" || id.contains("manual") || id.contains("ask") {
            self = .manual
        } else {
            self = .other
        }
    }

    /// Its place in a menu: by how much it may do without asking.
    var order: Int {
        switch self {
        case .plan: 0
        case .read: 1
        case .manual: 2
        case .other: 3
        case .edit: 4
        case .auto: 5
        case .bypass: 6
        }
    }

    /// Our name for it; nil where only the agent's own name says what it is.
    var word: String? {
        switch self {
        case .plan: "Plan"
        case .manual: "Manual"
        case .edit: "Accept edits"
        case .auto: "Auto"
        case .bypass: "Bypass permissions"
        case .read, .other: nil
        }
    }
}

/// The icon for one of an agent's modes. The modes and their names come from the agent; only the picture is ours.
enum ModeSymbol {
    static func of(_ id: String?) -> String {
        switch ModeKind(id) {
        case .plan: "list.bullet.rectangle"
        case .bypass: "bolt"
        case .auto: "wand.and.stars"
        case .edit: "pencil"
        case .read: "eye"
        case .manual, .other: "hand.raised"
        }
    }
}

/// One line under each mode in the composer's menu, for an agent that gives none ("Auto" vs "Bypass permissions"
/// meant nothing to a new user).
enum ModeWords {
    static func note(_ id: String) -> String? {
        switch ModeKind(id) {
        case .plan: "Plans first; changes nothing until you approve"
        case .bypass: "Runs everything without asking, even risky commands"
        case .auto: "Decides for itself; asks only for risky steps"
        case .edit: "Edits files without asking; asks before commands"
        case .manual: "Asks before edits and commands that change things"
        case .read, .other: nil
        }
    }

    /// What an agent without modes does before it acts, as its machine says (`AgentInfo.asks`); nil when the machine
    /// can't tell. An empty "Default" menu said nothing, and OpenCode then ran every command unasked (2027-01-01 walk).
    static func asking(_ asks: Bool?) -> (symbol: String, title: String, help: String)? {
        switch asks {
        case true?:
            (
                ModeSymbol.of("ask"), "Asks first",
                "Asks before edits, commands and steps outside its folder. This agent has no other modes."
            )
        case false?:
            (ModeSymbol.of("bypass"), "Bypass", "Runs everything without asking: this agent can’t ask on this machine.")
        case nil: nil
        }
    }
}

extension CoreError {
    /// What went wrong when starting or sending, in words a person can act on.
    var line: String {
        switch self {
        case .unreachable: "Can't reach the Core. Check it's running, then try again."
        case .runnerOffline: "That machine is offline. Pick another, or start it."
        case .runnerTimeout: "That machine didn't answer in time. Try again."
        case .invalid(let message, _), .conflict(let message), .notFound(let message): message
        case .rateLimited: "Too many tries. Wait a minute, then try again."
        case .unauthenticated: "This Mac isn't paired with the Core any more. Pair it again."
        case .incompatible: "The app and the Core don't match. Update the older one."
        case .cursorExpired, .unexpected: "That didn't work. Try again."
        }
    }
}

extension Error {
    /// What went wrong, for a toast: Core's own sentence when the failure is Core's.
    var plain: String { (self as? CoreError)?.line ?? localizedDescription }
}

/// A machine's error, said as one sentence a person can act on. The raw text stays available as the detail.
enum PlainError {
    /// The repo (`owner/name`) a session couldn't start in because nobody pushed to it, from the machine's words.
    static func emptyRepo(_ raw: String?) -> String? {
        guard let raw, let end = raw.range(of: " has no commits yet") else { return nil }
        return String(raw[..<end.lowerBound])
    }

    static func sentence(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "It stopped with an error." }
        let text = raw.lowercased()
        let known: [(String, String)] = [
            ("not logged in", "The agent isn't signed in on that machine. Sign in there, then try again."),
            ("isn't installed", "The agent isn't installed on that machine."),
            ("didn't answer within", "The agent took too long to start. Try again."),
            ("worktree", "The machine couldn't make a working copy of the project."),
            // Git's own words: an agent's provider says "authentication" too, about its key.
            ("authentication failed for '", "The machine couldn't sign in to the repository."),
            ("could not read username", "The machine couldn't sign in to the repository."),
            ("authentication", "The agent's account was refused. Check it in Settings → Logins."),
            ("could not read from remote", "The machine couldn't reach the repository."),
            ("no space left", "That machine is out of disk space."),
            ("stopped while starting", "The agent quit while starting. Try again."),
        ]
        if let match = known.first(where: { text.contains($0.0) }) { return match.1 }
        // Short, plain errors read fine as they are.
        if raw.count <= 80, !raw.contains(":"), !raw.contains("\n") { return raw }
        return "It stopped with an error."
    }
}
