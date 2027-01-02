import Foundation
import OpenAPIRuntime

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
    /// `config_option_update`: the agent's settings (model, mode, effort), each with its choices.
    case config([SessionTimeline.ConfigOption])
    /// `current_mode_update`: the mode the agent switched to.
    case currentMode(String)
    /// `usage_update`: how full the context is, and what the session has cost.
    case usage(SessionTimeline.ContextUsage)
    /// `available_commands_update`: the `/` commands the agent offers.
    case commands([SessionTimeline.AgentCommand])
    /// Anything else: not part of the thread.
    case other

    init(from decoder: any Decoder) throws {
        let update = try decoder.container(keyedBy: CodingKeys.self)
        switch try update.decode(String.self, forKey: .sessionUpdate) {
        case "agent_message_chunk": self = try TextChunk(from: decoder).map(Self.message) ?? .other
        case "agent_thought_chunk": self = try TextChunk(from: decoder).map(Self.thought) ?? .other
        case "plan": self = .plan(try update.decode([SessionTimeline.PlanEntry].self, forKey: .entries))
        case "tool_call", "tool_call_update": self = .toolCall(try ToolCallFields(from: decoder))
        case "config_option_update":
            self = .config(
                (try? update.decode([Lenient<SessionTimeline.ConfigOption>].self, forKey: .configOptions))?
                    .compactMap(\.value) ?? [])
        case "current_mode_update":
            self = (try? update.decode(String.self, forKey: .currentModeId)).map(Self.currentMode) ?? .other
        case "usage_update": self = (try? SessionTimeline.ContextUsage(from: decoder)).map(Self.usage) ?? .other
        case "available_commands_update":
            self = .commands(
                (try? update.decode([Lenient<SessionTimeline.AgentCommand>].self, forKey: .availableCommands))?
                    .compactMap(\.value) ?? [])
        default: self = .other
        }
    }

    private enum CodingKeys: String, CodingKey {
        case sessionUpdate, entries, configOptions, currentModeId, availableCommands
    }
}

/// One element of a list that may fail to decode without failing the list.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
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
    /// The text in `content` (a command's output, a search result); `nil` when the update carries none.
    let output: String?
    /// The command an `execute` step runs, from `rawInput`.
    let command: String?
    /// What the agent says the step is for, from `rawInput` (Claude Code's `description`, its wait's `reason`).
    let purpose: String?
    /// The whole of `rawInput`, as pretty-printed JSON; `nil` while it is empty or when `command` holds it.
    let input: String?
    /// What of `rawInput` a permission card shows in no other way: a host, a folder, a switched-off guard; `nil` when
    /// nothing is left.
    let unshown: String?
    /// The address a fetch would read, from `rawInput`.
    let url: String?
    /// The folder a command would run in, from `rawInput` (Codex names one with every command).
    let folder: String?
    /// The plan a "leave plan mode" request carries, from `rawInput` (Claude Code's `ExitPlanMode`).
    let plan: String?

    init(from decoder: any Decoder) throws {
        let call = try decoder.container(keyedBy: CodingKeys.self)
        id = try call.decode(String.self, forKey: .toolCallId)
        title = try? call.decodeIfPresent(String.self, forKey: .title)
        kind = try? call.decodeIfPresent(SessionTimeline.StepKind.self, forKey: .kind)
        status = try? call.decodeIfPresent(SessionTimeline.StepStatus.self, forKey: .status)
        paths = (try? call.decodeIfPresent([Location].self, forKey: .locations))?.map(\.path)
        let content = (try? call.decodeIfPresent([Content].self, forKey: .content)) ?? []
        let diffs = content.compactMap(\.diff)
        self.diffs = diffs.isEmpty ? nil : diffs
        let text = content.compactMap(\.text)
        output = text.isEmpty ? nil : text.joined(separator: "\n")
        // Each field on its own: a tool's `description` that isn't text must not lose the command.
        let input = try? call.decodeIfPresent([String: AnyScalar].self, forKey: .rawInput)
        command = input?["command"]?.string
        purpose = input?["description"]?.string ?? input?["reason"]?.string
        plan = input?["plan"]?.string
        url = input?["url"]?.string
        // A command says it already, and an agent sends `{}` first and fills it in later.
        let whole = try? call.decodeIfPresent(OpenAPIValueContainer.self, forKey: .rawInput)
        self.input = command != nil || input?.isEmpty == true ? nil : Self.text(whole)
        folder = command == nil ? nil : input?["cwd"]?.string
        var shown: Set<String> = []
        // Beside its command, what the agent calls it and how long it may take change nothing a person decides.
        // Without one, `description` can be the question itself.
        if command != nil { shown.formUnion(["command", "description", "timeout"]) }
        if folder != nil { shown.insert("cwd") }
        if !diffs.isEmpty { shown.formUnion(["file_path", "path", "old_string", "new_string", "content"]) }
        if plan != nil { shown.formUnion(["plan", "planFilePath"]) }
        // A fetch's `prompt` is what the agent asks itself about the page.
        if kind == .fetch, url != nil { shown.formUnion(["url", "prompt"]) }
        unshown = Self.rest(of: whole, without: shown)
    }

    private static func rest(of value: OpenAPIValueContainer?, without shown: Set<String>) -> String? {
        guard var object = value?.value as? [String: (any Sendable)?] else { return text(value) }
        // A switch left off is the same as none.
        for off in ["run_in_background", "replace_all"] where (object[off] ?? nil) as? Bool == false {
            object[off] = nil
        }
        object = object.filter { !shown.contains($0.key) }
        return object.isEmpty ? nil : text(try? OpenAPIValueContainer(unvalidatedValue: object))
    }

    private static func text(_ value: OpenAPIValueContainer?) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let value, let data = try? encoder.encode(value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private enum CodingKeys: String, CodingKey {
        case toolCallId, title, kind, status, locations, content, rawInput
    }

    private struct Location: Decodable { let path: String }

    /// One item of a tool call's `content`: a `diff`, or `content` holding text.
    private struct Content: Decodable {
        let diff: SessionTimeline.FileDiff?
        let text: String?

        init(from decoder: any Decoder) throws {
            let item = try decoder.container(keyedBy: CodingKeys.self)
            switch try item.decode(String.self, forKey: .type) {
            case "diff":
                diff = try? SessionTimeline.FileDiff(from: decoder)
                text = nil
            case "content":
                diff = nil
                text = try? item.decode(Inner.self, forKey: .content).text
            default:
                diff = nil
                text = nil
            }
        }

        private enum CodingKeys: String, CodingKey { case type, content }
        private struct Inner: Decodable { let text: String? }
    }
}

/// The data of an `ask` row: Core's shape, with the agent's ACP tool call inside.
struct AskRequest: Decodable, Equatable, Sendable {
    let id: String
    let toolCall: ToolCallFields?
    let options: [SessionTimeline.AskOption]
    let always: String?
    let parts: [SessionTimeline.AskPart]

    init(from decoder: any Decoder) throws {
        let ask = try decoder.container(keyedBy: CodingKeys.self)
        id = try ask.decode(String.self, forKey: .askID)
        toolCall = try? ask.decodeIfPresent(ToolCallFields.self, forKey: .toolCall)
        options = try ask.decode([SessionTimeline.AskOption].self, forKey: .options)
        always = try? ask.decodeIfPresent(String.self, forKey: .always)
        parts = (try? ask.decodeIfPresent([SessionTimeline.AskPart].self, forKey: .parts)) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case askID = "ask_id"
        case toolCall = "tool_call"
        case options, always, parts
    }
}
