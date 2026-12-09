extension SessionTimeline {
    /// One thing the thread shows, in the order it started.
    public struct Item: Identifiable, Equatable, Sendable {
        /// The seq of the row that started it: unique and stable while it grows.
        public let id: Int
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
        /// The option the user picked; `nil` while open.
        public internal(set) var chosenOptionID: String?

        public var isOpen: Bool { chosenOptionID == nil }
        /// The option the user picked, while it is one of ``options``.
        public var chosen: AskOption? { options.first { $0.id == chosenOptionID } }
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

        public init(from decoder: any Decoder) throws {
            let end = try decoder.container(keyedBy: CodingKeys.self)
            stopReason = try? end.decode(StopReason.self, forKey: .stopReason)
            usage = try? end.decodeIfPresent(Usage.self, forKey: .usage)
        }

        private enum CodingKeys: String, CodingKey {
            case stopReason = "stop_reason"
            case usage
        }
    }

    /// ACP `StopReason`.
    public enum StopReason: String, Decodable, Equatable, Sendable {
        case endTurn = "end_turn"
        case maxTokens = "max_tokens"
        case maxTurnRequests = "max_turn_requests"
        case refusal, cancelled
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
