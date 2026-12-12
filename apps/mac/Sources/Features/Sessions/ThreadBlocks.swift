import AinkradKit
import Foundation

/// The thread as the conversation shows it: the timeline's items, with each run of steps gathered into one block so a
/// busy turn reads as one card of work rather than a wall of rows. A plain value, so it is tested without UI.
enum ThreadBlock: Identifiable, Equatable {
    case you(id: Int, text: String)
    case answer(id: Int, text: String)
    /// Thinking, and how long it took.
    case thought(id: Int, text: String, seconds: Int)
    /// A run of steps, and when the run started and last moved.
    case steps(id: Int, [SessionTimeline.Step], span: ClosedRange<Date>)
    case ask(id: Int, SessionTimeline.Ask)
    /// A line about how a turn ended or the session changed: "You stopped it", an error.
    case note(id: Int, Note)

    struct Note: Equatable {
        enum Kind: Equatable { case quiet, caution, critical }
        let kind: Kind
        let text: String
    }

    var id: Int {
        switch self {
        case .you(let id, _), .answer(let id, _), .thought(let id, _, _), .steps(let id, _, _), .ask(let id, _),
            .note(let id, _):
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
            case .step(let step):
                if case .steps(let id, let steps, let span)? = blocks.last {
                    let end = max(span.upperBound, item.updatedAt)
                    blocks[blocks.count - 1] = .steps(id: id, steps + [step], span: span.lowerBound...end)
                } else {
                    blocks.append(.steps(id: item.id, [step], span: item.at...max(item.at, item.updatedAt)))
                }
            // An open ask waits in the composer, where the answer is typed; the thread keeps the answered ones.
            case .ask(let ask) where !ask.isOpen: blocks.append(.ask(id: item.id, ask))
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
        case .failed: Note(kind: .critical, text: error ?? "It stopped with an error.")
        case .interrupted: Note(kind: .caution, text: error ?? "It was interrupted. Send a message to go on.")
        case .ended: Note(kind: .quiet, text: "This AI Session ended.")
        default: nil
        }
    }
}
