import AinkradKit
import Foundation

/// The thread as the conversation shows it: the timeline's items, with each run of steps gathered into one block so a
/// busy turn reads as one card of work rather than a wall of rows. A plain value, so it is tested without UI.
enum ThreadBlock: Identifiable, Equatable {
    case you(id: Int, text: String)
    case answer(id: Int, text: String)
    /// Thinking, and how long it took.
    case thought(id: Int, text: String, seconds: Int)
    /// A run of work: steps, and the asks answered between them. When the run started and last moved, and how long
    /// of that it waited for you.
    case steps(id: Int, [Work], span: ClosedRange<Date>, waited: TimeInterval)
    /// A line about how a turn ended or the session changed: "You stopped it", an error.
    case note(id: Int, Note)

    /// One row of a steps card.
    enum Work: Equatable {
        case step(SessionTimeline.Step)
        case ask(SessionTimeline.Ask)

        var step: SessionTimeline.Step? { if case .step(let step) = self { step } else { nil } }
    }

    struct Note: Equatable {
        enum Kind: Equatable { case quiet, caution, critical }
        let kind: Kind
        let text: String
        /// The machine's own words, when the sentence above rephrases them.
        var detail: String? = nil
    }

    var id: Int {
        switch self {
        case .you(let id, _), .answer(let id, _), .thought(let id, _, _), .steps(let id, _, _, _), .note(let id, _):
            id
        }
    }

    static func blocks(_ items: [SessionTimeline.Item]) -> [ThreadBlock] {
        var blocks: [ThreadBlock] = []
        for item in items {
            switch item.content {
            case .user(let text): blocks.append(.you(id: item.id, text: text))
            case .message(let message):
                guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                blocks.append(.answer(id: item.id, text: message.text))
            case .thought(let message):
                let seconds = Int(item.updatedAt.timeIntervalSince(item.at).rounded())
                blocks.append(.thought(id: item.id, text: message.text, seconds: seconds))
            case .step(let step): add(.step(step), item, waited: 0, to: &blocks)
            // An open ask waits in the composer, where the answer is typed; the card keeps the answered ones as rows,
            // and the time it waited for you doesn't count as work.
            case .ask(let ask) where !ask.isOpen:
                add(.ask(ask), item, waited: item.updatedAt.timeIntervalSince(item.at), to: &blocks)
            case .ask: continue
            case .turnEnd(let end):
                if let note = note(for: end) { blocks.append(.note(id: item.id, note)) }
            case .state(let state, let error):
                if let note = note(for: state, error: error) { blocks.append(.note(id: item.id, note)) }
            case .gap:
                blocks.append(
                    .note(id: item.id, Note(kind: .quiet, text: "Some updates from the machine were lost here.")))
            }
        }
        return blocks
    }

    /// Adds a row to the steps card at the end, or starts one.
    private static func add(
        _ work: Work, _ item: SessionTimeline.Item, waited: TimeInterval, to blocks: inout [ThreadBlock]
    ) {
        if case .steps(let id, let rows, let span, let before)? = blocks.last {
            let end = max(span.upperBound, item.updatedAt)
            blocks[blocks.count - 1] = .steps(
                id: id, rows + [work], span: span.lowerBound...end, waited: before + waited)
        } else {
            blocks.append(.steps(id: item.id, [work], span: item.at...max(item.at, item.updatedAt), waited: waited))
        }
    }

    private static func note(for end: SessionTimeline.TurnEnd) -> Note? {
        switch end.stopReason {
        case .cancelled: Note(kind: .quiet, text: "You stopped it.")
        case .maxTokens: Note(kind: .caution, text: "It stopped: the answer reached its length limit.")
        case .maxTurnRequests: Note(kind: .caution, text: "It stopped: the turn reached its step limit.")
        case .refusal: Note(kind: .caution, text: "It declined to do this.")
        case .endTurn, nil: nil
        }
    }

    private static func note(for state: Components.Schemas.SessionState, error: String?) -> Note? {
        switch state {
        case .failed:
            Note(
                kind: .critical, text: PlainError.sentence(error),
                detail: error == PlainError.sentence(error) ? nil : error)
        case .interrupted: Note(kind: .caution, text: error ?? "It was interrupted. Send a message to go on.")
        case .ended: Note(kind: .quiet, text: "This AI Session ended.")
        default: nil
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
            ("authentication", "The machine couldn't sign in to the repository."),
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
