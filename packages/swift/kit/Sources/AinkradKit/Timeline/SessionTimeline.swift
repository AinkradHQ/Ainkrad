/// What a session's thread shows, folded from its ``SessionUpdateRow``s: user turns, assistant
/// messages and thinking (chunks merged), steps (merged by tool call), asks and their answers,
/// turn ends, state changes and gaps, plus the latest plan. A plain value, so the same rows
/// always give the same thread; the Sessions screen and iOS both render it.
///
/// Rows may arrive twice (history and the live stream overlap) or out of order (live events
/// before the history page that precedes them): a repeated seq is ignored and every row lands
/// in seq order.
public struct SessionTimeline: Equatable, Sendable {
    /// The thread, in the order its items started.
    public private(set) var items: [Item] = []
    /// The agent's plan; each `plan` update replaces the whole list.
    public private(set) var plan: [PlanEntry] = []

    /// Every row applied, by seq, so a late row can be put in its place.
    private var rows: [SessionUpdateRow] = []
    /// Where a tool call, an ask, or a message with an id sits in `items`.
    private var stepIndex: [String: Int] = [:]
    private var askIndex: [String: Int] = [:]
    private var messageIndex: [MessageKey: Int] = [:]
    /// The text item the previous chunk went to, until another item starts.
    private var lastChunk: ChunkTarget?

    public init(rows: some Sequence<SessionUpdateRow> = []) {
        for row in rows { apply(row) }
    }

    /// Adds one row, live or from history.
    public mutating func apply(_ row: SessionUpdateRow) {
        guard let last = rows.last, row.seq <= last.seq else {
            rows.append(row)
            fold(row)
            return
        }
        let place = rows.partitioningIndex { $0.seq >= row.seq }
        guard rows[place].seq != row.seq else { return }
        // ponytail: a late row refolds the whole thread, O(rows). It happens once per history
        // load at most; fold incrementally from `place` if threads get long enough to notice.
        rows.insert(row, at: place)
        let all = rows
        self = SessionTimeline()
        for row in all { apply(row) }
    }

    private mutating func fold(_ row: SessionUpdateRow) {
        switch row.update {
        case .user(let text): append(.user(text), seq: row.seq)
        case .acp(.message(let chunk)): appendText(chunk, seq: row.seq, thought: false)
        case .acp(.thought(let chunk)): appendText(chunk, seq: row.seq, thought: true)
        case .acp(.plan(let entries)): plan = entries
        case .acp(.toolCall(let fields)): updateStep(fields, seq: row.seq)
        case .ask(let request):
            askIndex[request.id] = items.count
            let ask = Ask(
                id: request.id,
                stepID: request.toolCall?.id,
                title: request.toolCall?.title ?? "",
                options: request.options
            )
            append(.ask(ask), seq: row.seq)
        case .answer(let askID, let optionID):
            guard let index = askIndex[askID], case .ask(var ask) = items[index].content else { return }
            ask.chosenOptionID = optionID
            items[index].content = .ask(ask)
        case .turnEnd(let end): append(.turnEnd(end), seq: row.seq)
        case .state(let state, let error): append(.state(state, error: error), seq: row.seq)
        case .gap(let range): append(.gap(range), seq: row.seq)
        case .acp(.other), .unknown: break
        }
    }

    private mutating func append(_ content: Content, seq: Int) {
        items.append(Item(id: seq, content: content))
        lastChunk = nil
    }

    /// Chunks join the message their `messageId` names; without one, the item the previous
    /// chunk went to, if it's the same kind (assistant text or thinking) and nothing started
    /// in between.
    private mutating func appendText(_ chunk: TextChunk, seq: Int, thought: Bool) {
        let target: Int? =
            if let id = chunk.messageID {
                messageIndex[MessageKey(id: id, thought: thought)]
            } else if let lastChunk, lastChunk.thought == thought {
                lastChunk.index
            } else {
                nil
            }
        if let target, var message = items[target].message {
            message.text += chunk.text
            items[target].content = thought ? .thought(message) : .message(message)
            lastChunk = ChunkTarget(index: target, thought: thought)
            return
        }
        if let id = chunk.messageID { messageIndex[MessageKey(id: id, thought: thought)] = items.count }
        let message = Message(id: chunk.messageID, text: chunk.text)
        append(thought ? .thought(message) : .message(message), seq: seq)
        lastChunk = ChunkTarget(index: items.count - 1, thought: thought)
    }

    /// Merges a `tool_call` or `tool_call_update` into its step: only the fields it carries
    /// change. Diffs are kept when a later update replaces `content` with plain output, so the
    /// Changes panel doesn't lose an edit once it completes.
    private mutating func updateStep(_ fields: ToolCallFields, seq: Int) {
        let index = stepIndex[fields.id] ?? items.count
        var step = Step(id: fields.id)
        if index < items.count, case .step(let existing) = items[index].content { step = existing }
        if let title = fields.title { step.title = title }
        if let kind = fields.kind { step.kind = kind }
        if let status = fields.status { step.status = status }
        if let paths = fields.paths { step.paths = paths }
        if let diffs = fields.diffs { step.diffs = diffs }
        if index < items.count {
            items[index].content = .step(step)
        } else {
            stepIndex[fields.id] = index
            append(.step(step), seq: seq)
        }
    }
}

/// Assistant text and thinking can share a `messageId`, but stay separate items.
private struct MessageKey: Hashable, Sendable {
    let id: String
    let thought: Bool
}

/// Where the previous chunk went.
private struct ChunkTarget: Equatable, Sendable {
    let index: Int
    let thought: Bool
}

extension SessionTimeline.Item {
    fileprivate var message: SessionTimeline.Message? {
        switch content {
        case .message(let message), .thought(let message): message
        default: nil
        }
    }
}

extension Array {
    /// The first index whose element matches `belongs`, for an array where every match comes
    /// after every non-match: a binary search.
    fileprivate func partitioningIndex(where belongs: (Element) -> Bool) -> Int {
        var low = startIndex
        var high = endIndex
        while low < high {
            let middle = (low + high) / 2
            if belongs(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
