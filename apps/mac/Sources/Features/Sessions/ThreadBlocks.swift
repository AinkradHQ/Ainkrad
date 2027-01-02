import AinkradKit
import Foundation

/// A longer run shows only its last steps until you ask for the rest.
private let longRun = 6
private let shownOfLongRun = 4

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
    /// A plan you answered: kept in the thread to check the work against (it vanished once approved). `approved` is
    /// false when you sent it back.
    case plan(id: Int, text: String, approved: Bool, choice: String)

    /// One row of a steps card.
    enum Work: Equatable {
        case step(SessionTimeline.Step)
        case ask(SessionTimeline.Ask)
        /// What it thought before the next step: shown in that step's details, not as a row of its own.
        case thought(String)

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
        case .you(let id, _), .answer(let id, _), .thought(let id, _, _), .steps(let id, _, _, _), .note(let id, _),
            .plan(let id, _, _, _):
            id
        }
    }

    /// The block that holds the history row `seq`: the last one that started at or before it.
    static func index(holding seq: Int, in blocks: [ThreadBlock]) -> Int? {
        blocks.lastIndex { $0.id <= seq }
    }

    static func blocks(_ items: [SessionTimeline.Item]) -> [ThreadBlock] {
        var blocks: [ThreadBlock] = []
        // A thought waits to see what follows: before a step it joins that step's card (agents like OpenCode think
        // before every tool call, and a row each split the work into a card per step); otherwise it stands alone.
        var held: (item: SessionTimeline.Item, text: String)?
        func release() {
            guard let thought = held else { return }
            held = nil
            blocks.append(.thought(id: thought.item.id, text: thought.text, seconds: seconds(thought.item)))
        }
        // A block of its own ends the wait: a held thought shows before it.
        func append(_ block: ThreadBlock) {
            release()
            blocks.append(block)
        }
        // An answered plan is one folded line, "You sent the plan back": its step ("Approve Plan · Failed", in red)
        // and the end of the turn it was sent back in ("You stopped it.") said a fault where the person only asked
        // for a change (2027-01-01 walk).
        let planned = Set(
            items.compactMap { item -> String? in
                guard case .ask(let ask) = item.content, !ask.isOpen, !(ask.plan ?? "").isEmpty else { return nil }
                return ask.stepID
            })
        var sentBack = false
        for item in items {
            switch item.content {
            case .user(let text):
                sentBack = false
                append(.you(id: item.id, text: text))
            case .message(let message):
                guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                append(.answer(id: item.id, text: message.text))
            case .thought(let message):
                let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                release()
                held = (item, text)
            case .step(let step) where planned.contains(step.id): continue
            case .step(let step):
                if let thought = held {
                    held = nil
                    add(.thought(thought.text), thought.item, waited: 0, to: &blocks)
                }
                add(.step(step), item, waited: 0, to: &blocks)
            // An open ask waits in the composer, where the answer is typed; the card keeps the answered ones as rows,
            // and the time it waited for you doesn't count as work.
            case .ask(let ask) where !ask.isOpen && !(ask.plan ?? "").isEmpty:
                let approved = ask.chosen.map { $0.kind == .allowOnce || $0.kind == .allowAlways } ?? false
                sentBack = !approved
                let choice = ask.chosen.map { PlanAnswer($0).title } ?? ""
                append(.plan(id: item.id, text: ask.plan ?? "", approved: approved, choice: choice))
            case .ask(let ask) where !ask.isOpen:
                add(.ask(ask), item, waited: item.updatedAt.timeIntervalSince(item.at), to: &blocks)
            case .ask: continue
            case .turnEnd(let end) where sentBack && end.stopReason == .cancelled: sentBack = false
            case .turnEnd(let end):
                if let note = note(for: end) { append(.note(id: item.id, note)) }
            case .state(let state, let error):
                if let note = note(for: state, error: error) { append(.note(id: item.id, note)) }
            case .gap:
                append(.note(id: item.id, Note(kind: .quiet, text: "Some updates from the machine were lost here.")))
            // Core's own line, like a switch to the next account at a usage limit: quiet, centred.
            case .note(let text): append(.note(id: item.id, Note(kind: .quiet, text: text)))
            }
        }
        release()
        return blocks
    }

    /// The first row a steps card shows: a long run starts at its fourth-last step, with the thought before it.
    static func firstShown(_ rows: [Work]) -> Int {
        let stepRows = rows.indices.filter { rows[$0].step != nil }
        guard stepRows.count > longRun else { return 0 }
        let start = stepRows[stepRows.count - shownOfLongRun]
        guard start > 0, case .thought = rows[start - 1] else { return start }
        return start - 1
    }

    private static func seconds(_ item: SessionTimeline.Item) -> Int {
        Int(item.updatedAt.timeIntervalSince(item.at).rounded())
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
        case .error:
            Note(
                kind: .caution, text: PlainError.sentence(end.error),
                detail: end.error == PlainError.sentence(end.error) ? nil : end.error)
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
