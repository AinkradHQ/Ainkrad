import Foundation

extension SessionTimeline {
    /// One thing the thread shows, in the order it started.
    public struct Item: Identifiable, Equatable, Sendable {
        /// The seq of the row that started it: unique and stable while it grows.
        public let id: Int
        /// When it started.
        public let at: Date
        /// When it last grew (a chunk, a step update): with `at`, how long it took.
        public internal(set) var updatedAt: Date
        public internal(set) var content: Content
    }

    public enum Content: Equatable, Sendable {
        /// A prompt the user sent.
        case user(String)
        /// Assistant text, merged from its chunks.
        case message(Message)
        /// The agent's thinking, shown collapsed.
        case thought(Message)
        /// One tool call, merged from its updates.
        case step(Step)
        /// A permission request, open until answered.
        case ask(Ask)
        /// A turn ended.
        case turnEnd(TurnEnd)
        /// The session changed state; `error` says why it failed.
        case state(Components.Schemas.SessionState, error: String?)
        /// The machine dropped these rows, so the thread has a hole here.
        case gap(ClosedRange<Int>)
        /// A quiet line from Core, like "first@x hit its usage limit. Switched to second@x."
        case note(String)
    }

    /// Streamed text: assistant output or thinking.
    public struct Message: Equatable, Sendable {
        /// ACP's `messageId`, when the agent sends one.
        public let id: String?
        public internal(set) var text: String
    }

    /// A tool call: "Reading `auth.rs`", "Running tests".
    public struct Step: Equatable, Sendable {
        /// ACP's `toolCallId`.
        public let id: String
        /// The agent's own title for it. It may be a raw command; the thread then shows the
        /// kind's verb and the first path instead.
        public internal(set) var title = ""
        public internal(set) var kind = StepKind.other
        public internal(set) var status = StepStatus.pending
        /// The files it touches, from ACP `locations`.
        public internal(set) var paths: [String] = []
        /// Its file edits, for the Changes panel.
        public internal(set) var diffs: [FileDiff] = []
        /// What it printed or found, as text.
        public internal(set) var output: String?
        /// The command an `execute` step runs.
        public internal(set) var command: String?
        /// The agent's own words for what the step is for (`rawInput`'s description, or a wait's reason).
        public internal(set) var purpose: String?
        /// A tool's arguments as the agent sent them (`rawInput`), as pretty-printed JSON; a command is in `command`.
        public internal(set) var input: String?
    }

    /// One of the agent's settings (ACP session config option): model, mode, effort, …
    public struct ConfigOption: Decodable, Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        /// What it is about: `model`, `mode`, `thought_level`, …
        public let category: String?
        public let currentValue: String?
        public let options: [Choice]

        public var current: Choice? { options.first { $0.value == currentValue } }

        public struct Choice: Decodable, Equatable, Sendable, Identifiable {
            public let value: String
            public let name: String
            public let description: String?
            public var id: String { value }
        }

        public init(from decoder: any Decoder) throws {
            let option = try decoder.container(keyedBy: CodingKeys.self)
            id = try option.decode(String.self, forKey: .id)
            name = try option.decode(String.self, forKey: .name)
            category = try? option.decodeIfPresent(String.self, forKey: .category)
            currentValue = try? option.decodeIfPresent(String.self, forKey: .currentValue)
            options = (try? option.decode([Lenient<Choice>].self, forKey: .options))?.compactMap(\.value) ?? []
        }

        init(id: String, name: String, category: String?, currentValue: String?, options: [Choice]) {
            self.id = id
            self.name = name
            self.category = category
            self.currentValue = currentValue
            self.options = options
        }

        private enum CodingKeys: String, CodingKey { case id, name, category, currentValue, options }
    }

    /// How full the agent's context is and what the session has cost so far (ACP `usage_update`).
    public struct ContextUsage: Decodable, Equatable, Sendable {
        public let used: Int
        public let size: Int
        /// Dollars, when the agent reports a cost.
        public let cost: Double?
        /// The model that answered, when the agent says (`_meta`).
        public let model: String?

        public var fraction: Double { size > 0 ? min(1, Double(used) / Double(size)) : 0 }

        public init(from decoder: any Decoder) throws {
            let usage = try decoder.container(keyedBy: CodingKeys.self)
            used = try usage.decode(Int.self, forKey: .used)
            size = try usage.decode(Int.self, forKey: .size)
            cost = try? usage.decodeIfPresent(Cost.self, forKey: .cost)?.amount
            model = try? usage.decodeIfPresent([String: AnyScalar].self, forKey: .meta)?["_claude/model"]?.string
        }

        private enum CodingKeys: String, CodingKey {
            case used, size, cost
            case meta = "_meta"
        }

        private struct Cost: Decodable { let amount: Double }
    }

    /// A `/` command the agent offers.
    public struct AgentCommand: Decodable, Equatable, Sendable, Identifiable {
        public let name: String
        public let description: String
        public var id: String { name }
    }

    /// ACP `ToolKind`: picks the step's icon.
    public enum StepKind: String, Decodable, Equatable, Sendable {
        case read, edit, delete, move, search, execute, think, fetch
        case switchMode = "switch_mode"
        case other

        /// A kind this build doesn't know reads as `.other`, which ACP defines for that case.
        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    /// ACP `ToolCallStatus`.
    public enum StepStatus: String, Decodable, Equatable, Sendable {
        case pending
        case inProgress = "in_progress"
        case completed, failed
    }

    /// One file edit an agent proposed or made (ACP `diff` content).
    public struct FileDiff: Decodable, Equatable, Sendable {
        public let path: String
        /// `nil` for a new file.
        public let oldText: String?
        public let newText: String

        /// The file is in the session's own folder. A path that isn't absolute is taken from that folder.
        // ponytail: goes by the machine keeping a session's files under `work/<session id>` (runner
        // `Workspaces::worktree`). If that layout changes, have the machine name the folder instead.
        public func isInside(_ session: String) -> Bool { !path.hasPrefix("/") || path.contains("/\(session)/") }
    }

    /// One line of the agent's plan (ACP `PlanEntry`).
    public struct PlanEntry: Decodable, Equatable, Sendable {
        public let content: String
        public let status: PlanStatus
    }

    /// ACP `PlanEntryStatus`.
    public enum PlanStatus: String, Decodable, Equatable, Sendable {
        case pending
        case inProgress = "in_progress"
        case completed
    }

    /// A permission request and, once answered, the choice.
    public struct Ask: Equatable, Sendable {
        /// Answer with this id (`POST /sessions/{id}/answer`).
        public let id: String
        /// The step it's about, when the agent named one.
        public let stepID: String?
        /// The step's title, like "Edit README.md".
        public let title: String
        /// The choices, in the agent's order.
        public let options: [AskOption]
        /// What kind of step it wants to take.
        public let kind: StepKind?
        /// The files it would touch.
        public let paths: [String]
        /// The command it wants to run.
        public let command: String?
        /// The folder the command would run in, when the agent names one.
        public let folder: String?
        /// The edits it wants to make.
        public let diffs: [FileDiff]
        /// The arguments (`rawInput`) the card shows in no other way, as pretty-printed JSON; `nil` when there are
        /// none.
        public let input: String?
        /// The address it wants to read (`rawInput.url`): the title is the agent's own words.
        public let url: String?
        /// The plan it asks you to approve before it leaves plan mode, as Markdown.
        public let plan: String?
        /// The command's kind (`gh run view --log`), when the person can always allow it in the project
        /// (`POST /permission-rules`): one plain command that runs inside the session's folder.
        public let always: String?
        /// A command made of several: each one, in order. Empty for a single command.
        public let parts: [AskPart]
        /// The option the user picked; `nil` while open.
        public internal(set) var chosenOptionID: String?
        /// The kind of the person's own rule that answered it; `nil` when they answered themselves.
        public internal(set) var rule: String?

        public var isOpen: Bool { chosenOptionID == nil }
        /// The option the user picked, while it is one of ``options``.
        public var chosen: AskOption? { options.first { $0.id == chosenOptionID } }
    }

    /// One command of an ``Ask`` that runs several.
    public struct AskPart: Decodable, Equatable, Sendable {
        public let command: String
        /// It only reads inside the session's folder.
        public let reads: Bool
    }

    /// One choice of an ``Ask``.
    public struct AskOption: Decodable, Equatable, Sendable {
        public let id: String
        /// Shown on the button, like "Yes".
        public let name: String
        /// `nil` for a kind this build doesn't know.
        public let kind: AskOptionKind?

        public init(from decoder: any Decoder) throws {
            let option = try decoder.container(keyedBy: CodingKeys.self)
            id = try option.decode(String.self, forKey: .id)
            name = try option.decode(String.self, forKey: .name)
            kind = try? option.decodeIfPresent(AskOptionKind.self, forKey: .kind)
        }

        private enum CodingKeys: String, CodingKey {
            case id = "option_id"
            case name, kind
        }
    }

    /// ACP `PermissionOptionKind`.
    public enum AskOptionKind: String, Decodable, Equatable, Sendable {
        case allowOnce = "allow_once"
        case allowAlways = "allow_always"
        case rejectOnce = "reject_once"
        case rejectAlways = "reject_always"
    }

    /// How a turn ended, and what it used.
    public struct TurnEnd: Decodable, Equatable, Sendable {
        /// ACP `StopReason`, like `end_turn` or `cancelled`; `nil` for one this build doesn't know.
        public let stopReason: StopReason?
        /// Tokens the turn used, when the agent reports them.
        public let usage: Usage?
        /// Why the turn ended badly (stop reason `error`): the agent's own words.
        public let error: String?

        public init(from decoder: any Decoder) throws {
            let end = try decoder.container(keyedBy: CodingKeys.self)
            stopReason = try? end.decode(StopReason.self, forKey: .stopReason)
            usage = try? end.decodeIfPresent(Usage.self, forKey: .usage)
            error = try? end.decodeIfPresent(String.self, forKey: .error)
        }

        private enum CodingKeys: String, CodingKey {
            case stopReason = "stop_reason"
            case usage, error
        }
    }

    /// ACP `StopReason`.
    public enum StopReason: String, Decodable, Equatable, Sendable {
        case endTurn = "end_turn"
        case maxTokens = "max_tokens"
        case maxTurnRequests = "max_turn_requests"
        case refusal, cancelled, error
    }

    /// What the turns on one model used: `model` is the value of the agent's model setting.
    public struct ModelUse: Equatable, Sendable {
        public let model: String
        public var input = 0
        public var output = 0
    }

    /// ACP `Usage` of one turn, as the agent reported it.
    public struct Usage: Decodable, Equatable, Sendable {
        public let inputTokens: Int
        public let outputTokens: Int
        public let totalTokens: Int
        public let cachedReadTokens: Int?
        public let cachedWriteTokens: Int?
    }
}

/// A JSON value read only for its string, so a `_meta` dictionary of mixed values still decodes.
struct AnyScalar: Decodable, Sendable {
    let string: String?
    init(from decoder: any Decoder) throws { string = try? decoder.singleValueContainer().decode(String.self) }
}
