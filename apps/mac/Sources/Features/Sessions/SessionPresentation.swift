import AinkradKit
import AinkradUI
import Foundation

/// Where a session stands, as people read it: the one source for every list, header, count, bell and alert. A
/// session that still has something running is never "ready", and one that stopped short is never "to review"
/// (2027-01-01 walk: a session running tests read "Ready", a failed one "Ready to review").
enum SessionPhase: Equatable {
    /// Something of it runs: a turn, or work its agent left running. It can be stopped.
    case working
    /// It asks: a permission or a plan is open, or its answer ended with a question.
    case asks
    /// It can't go on until something outside it changes: a limit, a login, a machine that restarted.
    case blocked
    /// Its agent or provider broke.
    case failed
    /// Nothing runs and nothing is open: its work waits for a look.
    case ready
    /// It ended.
    case done

    var label: String {
        switch self {
        case .working: "Working"
        case .asks: "Needs you"
        case .blocked: "Blocked"
        case .failed: "Failed"
        case .ready: "Ready"
        case .done: "Done"
        }
    }

    /// The tone, never alone: the label stands beside it (`StateBadge`, the row's square).
    var tone: Tone {
        switch self {
        case .working: .positive
        case .asks, .blocked: .caution
        case .failed: .critical
        case .ready: .accent
        case .done: .neutral
        }
    }

    /// It waits on a person: the "Needs you" group and the bell hold it.
    var needsYou: Bool { self == .asks || self == .blocked || self == .failed }
}

extension Components.Schemas.SessionState {
    /// The agent is on it: the row says what it is doing, the list counts it as working.
    var isRunning: Bool { self == .starting || self == .working }

    /// It ended: nothing more can be sent to it.
    var isOver: Bool { self == .ended }

    /// The agent holds its slot on the machine: it starts, works, or waits on your answer mid-step.
    var isBusy: Bool { self == .starting || self == .working || self == .asking }
}

extension Session {
    var phase: SessionPhase {
        switch state {
        case .starting, .working: .working
        case .asking: .asks
        case .interrupted: .blocked
        case .failed: .failed
        case .ended: .done
        case .waiting:
            switch needs?.kind {
            case .question: .asks
            case .blocked: .blocked
            case .failed: .failed
            case nil: .ready
            }
        }
    }

    /// The phase in a word; a session that has not begun says "Starting".
    var phaseLabel: String { state == .starting ? "Starting" : phase.label }

    /// It waits on a person: it asks, is blocked, or failed. An archived one was put away.
    var needsYou: Bool { archived != true && phase.needsYou }

    /// What it needs, its kind apart from the line: ("Blocked", "Its account is at its usage limit…"). Nil unless
    /// it needs you. An open permission or plan has no kind: its line already says what it wants.
    var need: (kind: String?, line: String)? {
        switch phase {
        case .asks: (state == .asking ? nil : "Asks", askSummary ?? needs?.text ?? "Asks you something")
        case .blocked: ("Blocked", needs?.text ?? error ?? "The machine restarted. Send a message to go on.")
        case .failed: ("Failed", PlainError.sentence(needs?.text ?? error))
        case .working, .ready, .done: nil
        }
    }

    /// `need` as one line: "Blocked: its account is at its usage limit…".
    var needLine: String? { need.map { need in need.kind.map { "\($0): \(need.line)" } ?? need.line } }

    /// What the open question is about, in a few words: "Wants to edit src/auth.ts". Nil when nothing is asked.
    var askSummary: String? { askLine(whole: false) }

    /// The same with a command in full: where it can be allowed unseen (the bell), all of it is shown.
    var askInFull: String? { askLine(whole: true) }

    private func askLine(whole: Bool) -> String? {
        guard state == .asking, let call = pendingAsk?.toolCall.value else { return nil }
        return Self.askLine(kind: call["kind"] as? String, title: call["title"] as? String, whole: whole)
    }

    /// Its open request can be answered in place, without reading more: a permission that offers "allow once" and a
    /// refusal. A plan is read first.
    var answersInPlace: Bool {
        guard state == .asking, let ask = pendingAsk, planToSendBack == nil else { return false }
        return ask.options.contains { $0.kind == "allow_once" } && ask.options.contains { $0.kind.hasPrefix("reject") }
    }

    /// The open question asks to change files (an edit, delete or move), not to run a command or read a page.
    var asksToChangeFiles: Bool {
        ["edit", "delete", "move"].contains(pendingAsk?.toolCall.value["kind"] as? String ?? "")
    }

    /// The open question is a plan to approve, with the answer that sends it back: its "keep planning" option.
    var planToSendBack: (askID: String, option: String)? {
        guard let ask = pendingAsk, ask.toolCall.value["kind"] as? String == "switch_mode",
            let back = ask.options.first(where: { $0.kind.hasPrefix("reject") }) ?? ask.options.last
        else { return nil }
        return (ask.askId, back.optionId)
    }

    /// One sentence for what an ask wants, used by the row, the bell and the ask card alike. `whole`: a command
    /// is not cut.
    nonisolated static func askLine(kind: String?, title: String?, whole: Bool = false) -> String {
        let title = title.flatMap { $0.isEmpty ? nil : $0 }
        switch kind {
        case "edit", "delete", "move": return title.map { "Wants to \($0.lowercasedFirst)" } ?? "Wants to change files"
        // The command itself, so the Now list and the bell say what would run (2026-12-26 live pass).
        case "execute":
            let command = title?.trimmingCharacters(in: CharacterSet(charactersIn: "` ")) ?? ""
            guard !command.isEmpty, command != "Terminal" else { return "Wants to run a command" }
            return "Wants to run \(command.count > 60 && !whole ? String(command.prefix(59)) + "…" : command)"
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
