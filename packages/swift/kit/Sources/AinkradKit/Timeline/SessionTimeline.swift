import Foundation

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
    /// The agent's settings (model, mode, effort) and their current values, as it last reported them.
    public private(set) var config: [ConfigOption] = []
    /// How full the context is and what it has cost, as last reported.
    public private(set) var usage: ContextUsage?
    /// The tokens each model used, in the order the session came to them. A turn counts for the model the agent
    /// was on when it ended: a model picked while it worked is taken after that turn.
    public private(set) var modelUse: [ModelUse] = []
    /// The `/` commands the agent offers.
    public private(set) var commands: [AgentCommand] = []
    /// The names of the images and files sent with a message, by the message item's id.
    public private(set) var attachments: [Int: [String]] = [:]
    /// The snapshot of the files taken just before a message, by the message item's id.
    public private(set) var checkpoints: [Int: String] = [:]
    /// The setting in one category (`model`, `mode`), if the agent reported it.
    public func setting(_ category: String) -> ConfigOption? { config.first { $0.category == category } }

    /// Every step, in order.
    public var steps: [Step] { items.compactMap { if case .step(let step) = $0.content { step } else { nil } } }

    /// Every file edit the agent made, in order.
    public var edits: [FileDiff] { steps.flatMap(\.diffs) }

    /// Its edits to the session's own files: the agent's notes to itself elsewhere on the machine (a plan file in its
    /// home folder) are no change to the work.
    public func edits(in session: String) -> [FileDiff] { edits.filter { $0.isInside(session) } }

    /// The agent changed files or committed after Ainkrad last pushed (its "Pushed …" note): its pull request lacks
    /// them. A commit counts too: an agent that edits with the shell (`echo … >> README.md && git commit`) shows no
    /// diff (2026-12-26 walk). False before any push, or with no note (pushed by an older machine).
    public var editedSincePush: Bool {
        guard let pushed = lastPush else { return false }
        return items[(pushed + 1)...].contains {
            guard case .step(let step) = $0.content else { return false }
            return !step.diffs.isEmpty || step.command.map(Self.commits) == true
        }
    }

    /// Where the last "Pushed <branch>" note sits in `items`: the machine writes one after each push it makes for a
    /// pull request (packages/rust/runner, `requests.rs`). Nil before any push, or one from a machine that wrote none.
    public var lastPush: Int? {
        items.lastIndex { if case .note(let text) = $0.content { text.hasPrefix("Pushed ") } else { false } }
    }

    /// The open question, the latest ask not answered yet; nil when nothing waits.
    public var openAsk: Ask? {
        for item in items.reversed() { if case .ask(let ask) = item.content, ask.isOpen { return ask } }
        return nil
    }

    /// A shell command runs `git commit`, in any part of a `&&`, `;` or `|` chain: `git`, its own options (`-C dir`,
    /// `-c key=value`, `--no-pager`), then `commit` as its own word. Not `git commit-tree`, and not the words quoted
    /// in an `echo` or a `git log --grep`.
    static func commits(_ command: String) -> Bool {
        // Each quoted string reads as one empty word, so what it says never reads as a command.
        let unquoted = command.replacing(#/"(?:[^"\\]|\\.)*"|'[^']*'/#, with: "''")
        return unquoted.split(whereSeparator: { "&|;\n".contains($0) }).contains { part in
            var words = part.split(whereSeparator: \.isWhitespace)[...]
            guard words.popFirst() == "git" else { return false }
            return gitCommand(words).first == "commit"
        }
    }

    /// The words after `git`'s own options (`-C dir`, `-c key=value`, `--no-pager`): its command and arguments.
    public static func gitCommand<Word: StringProtocol>(_ words: ArraySlice<Word>) -> ArraySlice<Word> {
        var words = words
        while let word = words.first, word.hasPrefix("-") {
            words = words.dropFirst()
            if word == "-C" || word == "-c" { words = words.dropFirst() }
        }
        return words
    }

    /// Every row applied, by seq, so a late row can be put in its place.
    private var rows: [SessionUpdateRow] = []
    /// Where a tool call, an ask, or a message with an id sits in `items`.
    private var stepIndex: [String: Int] = [:]
    private var askIndex: [String: Int] = [:]
    private var messageIndex: [MessageKey: Int] = [:]
    /// The text item the previous chunk went to, until another item starts.
    private var lastChunk: ChunkTarget?

    /// This thread with the rows of `live` that come after it on top. A history loads in seq order, so it folds once per
    /// row; live rows that arrived first, applied into it instead, made every history row late, and each refolded the
    /// whole thread (11 s for a 5,000-row OpenCode turn).
    public func adding(liveFrom live: SessionTimeline) -> SessionTimeline {
        let last = rows.last?.seq ?? 0
        var shown = self
        for row in live.rows where row.seq > last { shown.apply(row) }
        return shown
    }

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
        // ponytail: a late row refolds the whole thread, O(rows). Only a live row that overtook another lands here:
        // a history loads apart and takes live rows on top (`adding(liveFrom:)`). Fold from `place` if that grows.
        rows.insert(row, at: place)
        let all = rows
        self = SessionTimeline()
        for row in all { apply(row) }
    }

    private mutating func fold(_ row: SessionUpdateRow) {
        switch row.update {
        case .user(let text, let sent, let checkpoint):
            if !sent.isEmpty { attachments[row.seq] = sent }
            if let checkpoint { checkpoints[row.seq] = checkpoint }
            append(.user(text), seq: row.seq, at: row.at)
        case .acp(.message(let chunk)): appendText(chunk, seq: row.seq, at: row.at, thought: false)
        case .acp(.thought(let chunk)): appendText(chunk, seq: row.seq, at: row.at, thought: true)
        case .acp(.plan(let entries)): plan = entries
        case .acp(.config(let options)): config = options
        case .acp(.currentMode(let mode)):
            if let index = config.firstIndex(where: { $0.category == "mode" }) {
                let old = config[index]
                config[index] = ConfigOption(
                    id: old.id, name: old.name, category: old.category, currentValue: mode, options: old.options)
            }
        case .acp(.usage(let reported)): usage = reported
        case .acp(.commands(let list)): commands = list
        case .acp(.toolCall(let fields)): updateStep(fields, seq: row.seq, at: row.at)
        case .ask(let request):
            askIndex[request.id] = items.count
            let ask = Ask(
                id: request.id,
                stepID: request.toolCall?.id,
                title: request.toolCall?.title ?? "",
                options: request.options,
                kind: request.toolCall?.kind,
                paths: request.toolCall?.paths ?? [],
                command: request.toolCall?.command,
                folder: request.toolCall?.folder,
                diffs: request.toolCall?.diffs ?? [],
                input: request.toolCall?.unshown,
                url: request.toolCall?.url,
                plan: request.toolCall?.plan,
                always: request.always,
                parts: request.parts
            )
            append(.ask(ask), seq: row.seq, at: row.at)
        case .answer(let askID, let optionID, let rule):
            guard let index = askIndex[askID], case .ask(var ask) = items[index].content else { return }
            ask.chosenOptionID = optionID
            ask.rule = rule
            items[index].content = .ask(ask)
            // When it was answered: the time between asking and answering was spent waiting for the user.
            items[index].updatedAt = row.at
        case .turnEnd(let end):
            if let used = end.usage, let on = setting("model")?.currentValue {
                let place = modelUse.firstIndex { $0.model == on } ?? modelUse.endIndex
                if place == modelUse.endIndex { modelUse.append(ModelUse(model: on)) }
                modelUse[place].input += used.inputTokens
                modelUse[place].output += used.outputTokens
            }
            append(.turnEnd(end), seq: row.seq, at: row.at)
        case .state(let state, let error): append(.state(state, error: error), seq: row.seq, at: row.at)
        case .gap(let range): append(.gap(range), seq: row.seq, at: row.at)
        case .note(let text): append(.note(text), seq: row.seq, at: row.at)
        case .acp(.other), .unknown: break
        }
    }

    private mutating func append(_ content: Content, seq: Int, at: Date) {
        items.append(Item(id: seq, at: at, updatedAt: at, content: content))
        lastChunk = nil
    }

    /// Chunks join the message their `messageId` names; without one, the item the previous
    /// chunk went to, if it's the same kind (assistant text or thinking) and nothing started
    /// in between.
    private mutating func appendText(_ chunk: TextChunk, seq: Int, at: Date, thought: Bool) {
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
            items[target].updatedAt = at
            lastChunk = ChunkTarget(index: target, thought: thought)
            return
        }
        if let id = chunk.messageID { messageIndex[MessageKey(id: id, thought: thought)] = items.count }
        let message = Message(id: chunk.messageID, text: chunk.text)
        append(thought ? .thought(message) : .message(message), seq: seq, at: at)
        lastChunk = ChunkTarget(index: items.count - 1, thought: thought)
    }

    /// Merges a `tool_call` or `tool_call_update` into its step: only the fields it carries
    /// change. Diffs are kept when a later update replaces `content` with plain output, so the
    /// Changes panel doesn't lose an edit once it completes.
    private mutating func updateStep(_ fields: ToolCallFields, seq: Int, at: Date) {
        let index = stepIndex[fields.id] ?? items.count
        var step = Step(id: fields.id)
        if index < items.count, case .step(let existing) = items[index].content { step = existing }
        if let title = fields.title { step.title = title }
        if let kind = fields.kind { step.kind = kind }
        if let status = fields.status { step.status = status }
        if let paths = fields.paths { step.paths = paths }
        if let diffs = fields.diffs { step.diffs = diffs }
        if let output = fields.output { step.output = output }
        if let command = fields.command { step.command = command }
        if let purpose = fields.purpose { step.purpose = purpose }
        if let input = fields.input { step.input = input }
        if index < items.count {
            items[index].content = .step(step)
            items[index].updatedAt = at
        } else {
            stepIndex[fields.id] = index
            append(.step(step), seq: seq, at: at)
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
