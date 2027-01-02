import AinkradKit
import AinkradUI
import Foundation
import OpenAPIRuntime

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
    var askSummary: String? {
        guard state == .asking, let call = pendingAsk?.toolCall.value else { return nil }
        return Self.askLine(kind: call["kind"] as? String, title: call["title"] as? String)
    }

    /// All of what the open request would do: the whole command, or the address it would read. Nil when that isn't
    /// known here (an edit, a tool of the agent's own, no command given): it is then opened, never answered unread
    /// from the bell or the launcher. The same when the request carries more than that.
    var askInFull: String? {
        guard let ask = openRequest, ask.input == nil else { return nil }
        switch ask.kind {
        case .execute:
            guard let command = ask.command, !command.isEmpty else { return nil }
            return "Wants to run \(command)" + (ask.folder.map { " in \($0)" } ?? "")
        // The address from its arguments, never the title: that is the agent's words.
        case .fetch: return ask.url.map { "Wants to read a web page: \($0)" }
        default: return nil
        }
    }

    /// The open request, read by the thread's own decoder, as the ask card reads it, so the two never differ.
    private var openRequest: SessionTimeline.Ask? {
        guard state == .asking, let pendingAsk, let json = try? JSONEncoder().encode(pendingAsk),
            let data = try? JSONDecoder().decode(OpenAPIObjectContainer.self, from: json),
            let row = try? SessionUpdateRow(
                Components.Schemas.SessionUpdateRow(seq: 1, at: Date(timeIntervalSince1970: 0), kind: .ask, data: data))
        else { return nil }
        return SessionTimeline(rows: [row]).openAsk
    }

    /// Its open request can be answered in place, without reading more: all of it can be shown, and it offers "allow
    /// once" and a refusal. A plan is read first.
    var answersInPlace: Bool {
        !asksAPlan && askInFull != nil && answerOption(allow: true) != nil && answerOption(allow: false) != nil
    }

    /// The open request is a plan to approve.
    var asksAPlan: Bool { pendingAsk?.toolCall.value["kind"] as? String == "switch_mode" }

    /// What the bell and the project page show whole above "Deny" and "Allow once": nil when the request isn't answered in place, or is
    /// too long to read there (it is then opened).
    var askOnTheBell: String? {
        // ponytail: a fixed length and line count, not a measured height; the launcher measures its own box.
        guard answersInPlace, let whole = askInFull, whole.count <= 400,
            whole.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count <= 12
        else { return nil }
        return whole
    }

    /// The option "Allow once" or "Deny" sends, nil when the request offers none: an allow is never an "always", and a
    /// deny is never an approval.
    func answerOption(allow: Bool) -> String? {
        let options = pendingAsk?.options ?? []
        if allow { return options.first { $0.kind == "allow_once" }?.optionId }
        return (options.first { $0.kind == "reject_once" } ?? options.first { $0.kind.hasPrefix("reject") })?.optionId
    }

    /// The open question is a plan to approve, with the answer that sends it back: its "keep planning" option. Nil
    /// for a plan that offers no refusal: typed words never approve one.
    var planToSendBack: (askID: String, option: String)? {
        guard asksAPlan, let ask = pendingAsk, let back = answerOption(allow: false) else { return nil }
        return (ask.askId, back)
    }

    /// One sentence for what an ask wants, used by the row, the bell and the ask card alike.
    nonisolated static func askLine(kind: String?, title: String?) -> String {
        let title = title.flatMap { $0.isEmpty ? nil : $0 }
        switch kind {
        case "edit", "delete", "move": return title.map { "Wants to \($0.lowercasedFirst)" } ?? "Wants to change files"
        // The command itself, so the Now list and the bell say what would run (2026-12-26 live pass).
        case "execute":
            let command = title?.trimmingCharacters(in: CharacterSet(charactersIn: "` ")) ?? ""
            guard !command.isEmpty, command != "Terminal" else { return "Wants to run a command" }
            return "Wants to run \(command.count > 60 ? String(command.prefix(59)) + "…" : command)"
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
