import AinkradKit
import Foundation

/// The icon for one of an agent's modes. The modes and their names come from the agent; only the picture is ours.
enum ModeSymbol {
    static func of(_ id: String?) -> String {
        let id = (id ?? "").lowercased()
        if id.contains("plan") { return "list.bullet.rectangle" }
        if id.contains("bypass") || id.contains("full") || id.contains("yolo") { return "bolt" }
        if id.contains("auto") { return "wand.and.stars" }
        if id.contains("edit") || id.contains("write") { return "pencil" }
        if id.contains("read") { return "eye" }
        return "hand.raised"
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

/// A machine's error, said as one sentence a person can act on. The raw text stays available as the detail.
enum PlainError {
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
