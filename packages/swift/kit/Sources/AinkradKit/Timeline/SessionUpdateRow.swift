import Foundation

/// One entry of a session's history (contracts §AI Sessions): `{seq, at, kind, data}`, with
/// `data` read into what ``SessionTimeline`` shows. Comes from `GET /sessions/{id}/updates` or
/// from a `session.update` event.
public struct SessionUpdateRow: Decodable, Equatable, Sendable {
    /// Position in the session's history, from 1.
    public let seq: Int
    /// When it happened.
    public let at: Date
    let update: Update

    init(seq: Int, at: Date, update: Update) {
        self.seq = seq
        self.at = at
        self.update = update
    }

    /// A row from the generated client, read again as this type. The client keeps `data` as an
    /// untyped JSON tree; reading that tree field by field would duplicate the decoding below.
    public init(_ row: Components.Schemas.SessionUpdateRow) throws {
        self = try CoreJSON.decoder().decode(Self.self, from: CoreJSON.encoder().encode(row))
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        seq = try row.decode(Int.self, forKey: .seq)
        at = try row.decode(Date.self, forKey: .at)
        // A kind this build doesn't know, or data it can't read, is kept as `.unknown` rather
        // than failing the row, so a newer Core never breaks an older app's history.
        update = (try? Self.update(kind: row.decode(String.self, forKey: .kind), in: row)) ?? .unknown
    }

    private static func update(kind: String, in row: KeyedDecodingContainer<CodingKeys>) throws -> Update {
        switch kind {
        case "user":
            let user = try row.decode(User.self, forKey: .data)
            return .user(
                text: user.text, attachments: (user.attachments ?? []).map { $0.name ?? "Attachment" },
                checkpoint: user.checkpoint)
        case "acp": return .acp(try row.decode(ACPUpdate.self, forKey: .data))
        case "ask": return .ask(try row.decode(AskRequest.self, forKey: .data))
        case "answer":
            let answer = try row.decode(Answer.self, forKey: .data)
            return .answer(askID: answer.askID, optionID: answer.optionID, rule: answer.rule)
        case "turn_end": return .turnEnd(try row.decode(SessionTimeline.TurnEnd.self, forKey: .data))
        case "state":
            let state = try row.decode(State.self, forKey: .data)
            return .state(state.state, error: state.error)
        case "note":
            struct Note: Decodable { let text: String }
            return .note(try row.decode(Note.self, forKey: .data).text)
        case "gap":
            let gap = try row.decode(Gap.self, forKey: .data)
            return gap.from <= gap.to ? .gap(gap.from...gap.to) : .unknown
        default: return .unknown
        }
    }

    private enum CodingKeys: String, CodingKey {
        case seq, at, kind, data
    }
}

/// What a row records: `kind` picks the case, `data` holds its fields.
enum Update: Equatable, Sendable {
    /// The prompt the user sent, and the names of the images and files sent with it.
    case user(text: String, attachments: [String] = [], checkpoint: String? = nil)
    /// One ACP `SessionUpdate`.
    case acp(ACPUpdate)
    /// The agent asked for permission.
    case ask(AskRequest)
    /// The user answered an ask.
    case answer(askID: String, optionID: String, rule: String?)
    /// A turn ended.
    case turnEnd(SessionTimeline.TurnEnd)
    /// The session changed state.
    case state(Components.Schemas.SessionState, error: String?)
    /// The machine dropped these rows.
    case gap(ClosedRange<Int>)
    /// A quiet line for the person from Core, like "Switched to work@example.com".
    case note(String)
    /// Nothing this build shows.
    case unknown

}

private struct User: Decodable {
    let text: String
    let attachments: [Attachment]?
    let checkpoint: String?

    struct Attachment: Decodable { let name: String? }
}
private struct Answer: Decodable {
    let askID: String
    let optionID: String
    let rule: String?

    enum CodingKeys: String, CodingKey {
        case askID = "ask_id"
        case optionID = "option_id"
        case rule
    }
}
private struct State: Decodable {
    let state: Components.Schemas.SessionState
    let error: String?
}
private struct Gap: Decodable {
    let from: Int
    let to: Int
}
