/// The parts of an ACP v1 `SessionUpdate` the thread shows (contracts §Session updates). Fields
/// are read leniently: an agent may leave any of them out, and a value this build doesn't know
/// is skipped rather than failing the row.
enum ACPUpdate: Decodable, Equatable, Sendable {
    /// `agent_message_chunk`: assistant text.
    case message(TextChunk)
    /// `agent_thought_chunk`: the agent thinking aloud.
    case thought(TextChunk)
    /// `plan`: the whole plan, replacing the last one.
    case plan([SessionTimeline.PlanEntry])
    /// `tool_call` or `tool_call_update`: the fields of one step that changed.
    case toolCall(ToolCallFields)
    /// Anything else, like `usage_update` or `available_commands_update`: not part of the
    /// thread.
    case other

    init(from decoder: any Decoder) throws {
        let update = try decoder.container(keyedBy: CodingKeys.self)
        switch try update.decode(String.self, forKey: .sessionUpdate) {
        case "agent_message_chunk": self = try TextChunk(from: decoder).map(Self.message) ?? .other
        case "agent_thought_chunk": self = try TextChunk(from: decoder).map(Self.thought) ?? .other
        case "plan": self = .plan(try update.decode([SessionTimeline.PlanEntry].self, forKey: .entries))
        case "tool_call", "tool_call_update": self = .toolCall(try ToolCallFields(from: decoder))
        default: self = .other
        }
    }

    private enum CodingKeys: String, CodingKey {
        case sessionUpdate, entries
    }
}

/// A piece of streamed text and the message it belongs to.
struct TextChunk: Equatable, Sendable {
    let text: String
    let messageID: String?

    /// `nil` for content that isn't text, like an image.
    init?(from decoder: any Decoder) throws {
        let chunk = try decoder.container(keyedBy: CodingKeys.self)
        let content = try chunk.nestedContainer(keyedBy: ContentKeys.self, forKey: .content)
        guard try content.decode(String.self, forKey: .type) == "text" else { return nil }
        text = try content.decode(String.self, forKey: .text)
        messageID = try chunk.decodeIfPresent(String.self, forKey: .messageId)
    }

    private enum CodingKeys: String, CodingKey {
        case content, messageId
    }

    private enum ContentKeys: String, CodingKey {
        case type, text
    }
}

/// An ACP `ToolCall` or `ToolCallUpdate`: only `toolCallId` is always there.
struct ToolCallFields: Decodable, Equatable, Sendable {
    let id: String
    let title: String?
    let kind: SessionTimeline.StepKind?
    let status: SessionTimeline.StepStatus?
    let paths: [String]?
    /// The file edits in `content`; `nil` when the update carries none.
    let diffs: [SessionTimeline.FileDiff]?

    init(from decoder: any Decoder) throws {
        let call = try decoder.container(keyedBy: CodingKeys.self)
        id = try call.decode(String.self, forKey: .toolCallId)
        title = try? call.decodeIfPresent(String.self, forKey: .title)
        kind = try? call.decodeIfPresent(SessionTimeline.StepKind.self, forKey: .kind)
        status = try? call.decodeIfPresent(SessionTimeline.StepStatus.self, forKey: .status)
        paths = (try? call.decodeIfPresent([Location].self, forKey: .locations))?.map(\.path)
        let diffs = (try? call.decodeIfPresent([Content].self, forKey: .content))?.compactMap(\.diff) ?? []
        self.diffs = diffs.isEmpty ? nil : diffs
    }

    private enum CodingKeys: String, CodingKey {
        case toolCallId, title, kind, status, locations, content
    }

    private struct Location: Decodable { let path: String }

    /// One item of a tool call's `content`; only `diff` items matter here.
    private struct Content: Decodable {
        let diff: SessionTimeline.FileDiff?

        init(from decoder: any Decoder) throws {
            let item = try decoder.container(keyedBy: CodingKeys.self)
            diff =
                try item.decode(String.self, forKey: .type) == "diff"
                ? try SessionTimeline.FileDiff(from: decoder) : nil
        }

        private enum CodingKeys: String, CodingKey { case type }
    }
}

/// The data of an `ask` row: Core's shape, with the agent's ACP tool call inside.
struct AskRequest: Decodable, Equatable, Sendable {
    let id: String
    let toolCall: ToolCallFields?
    let options: [SessionTimeline.AskOption]

    init(from decoder: any Decoder) throws {
        let ask = try decoder.container(keyedBy: CodingKeys.self)
        id = try ask.decode(String.self, forKey: .askID)
        toolCall = try? ask.decodeIfPresent(ToolCallFields.self, forKey: .toolCall)
        options = try ask.decode([SessionTimeline.AskOption].self, forKey: .options)
    }

    private enum CodingKeys: String, CodingKey {
        case askID = "ask_id"
        case toolCall = "tool_call"
        case options
    }
}
