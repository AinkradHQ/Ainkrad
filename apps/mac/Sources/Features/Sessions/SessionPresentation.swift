import AinkradKit
import AinkradUI
import Foundation

/// A session's state as people read it: one word and a tone, the tone never alone (`StateBadge`, the row's square).
extension Components.Schemas.SessionState {
    var label: String {
        switch self {
        case .starting: "Starting"
        case .working: "Working"
        case .waiting: "Ready"
        case .asking: "Needs you"
        case .interrupted: "Interrupted"
        case .ended: "Done"
        case .failed: "Stopped with an error"
        }
    }

    var tone: Tone {
        switch self {
        case .working: .positive
        case .asking, .interrupted: .caution
        case .failed: .critical
        case .starting, .waiting: .accent
        case .ended: .neutral
        }
    }

    /// The agent is on it: the row says what it is doing, the list counts it as working.
    var isRunning: Bool { self == .starting || self == .working }

    /// It ended: nothing more can be sent to it.
    var isOver: Bool { self == .ended }

    /// The agent holds its slot on the machine: it starts, works, or waits on your answer mid-step.
    var isBusy: Bool { self == .starting || self == .working || self == .asking }
}

extension Session {
    /// It waits on a person: it asks something.
    var needsYou: Bool { state == .asking }

    /// What the open question is about, in a few words: "Wants to edit src/auth.ts". Nil when nothing is asked.
    var askSummary: String? {
        guard state == .asking, let call = pendingAsk?.toolCall.value else { return nil }
        return Self.askLine(kind: call["kind"] as? String, title: call["title"] as? String)
    }

    /// One sentence for what an ask wants, used by the row, the bell and the ask card alike.
    nonisolated static func askLine(kind: String?, title: String?) -> String {
        let title = title.flatMap { $0.isEmpty ? nil : $0 }
        switch kind {
        case "edit", "delete", "move": return title.map { "Wants to \($0.lowercasedFirst)" } ?? "Wants to change files"
        case "execute": return "Wants to run a command"
        case "fetch": return "Wants to read a web page"
        case "switch_mode": return "Has a plan, and wants to start on it"
        default: return title.map { "Asks: \($0)" } ?? "Asks you something"
        }
    }
}

extension String {
    /// "Edit src/a.ts" → "edit src/a.ts", for a title read inside a sentence.
    fileprivate var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
