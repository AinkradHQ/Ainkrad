import Foundation
import OpenAPIRuntime

/// What the event stream yields.
public enum CoreEvent: Sendable {
    /// Something changed on Core.
    case event(Event)
    /// Events were missed and can't be replayed (the cursor fell out of retention): reload every
    /// store from REST, then keep reading.
    case resync
    /// The stream connected (`true`) or lost Core and is retrying (`false`); sent when that changes.
    case link(Bool)
}

/// One entry of Core's event log (contracts §Events): `{seq, at, kind, subject, data}`.
public struct Event: Sendable {
    /// Position in the log; the SSE `id`.
    public let seq: Int
    /// When it happened.
    public let at: Date
    /// Like `session.update`. A string, not an enum: a newer Core may send kinds this build
    /// doesn't know, and readers skip those.
    public let kind: String
    /// The id of what changed.
    public let subject: String
    /// The whole event as sent, so `data` is decoded as the type its `kind` names, by the
    /// reader that knows it, instead of into an untyped tree here.
    private let json: Data

    /// Reads one SSE `data:` payload.
    public init(json: Data) throws {
        let header = try CoreJSON.decoder().decode(Header.self, from: json)
        seq = header.seq
        at = header.at
        kind = header.kind
        subject = header.subject
        self.json = json
    }

    /// The event's `data` as `type`, like ``SessionUpdateRow`` for `session.update`.
    public func data<Payload: Decodable>(as type: Payload.Type) throws -> Payload {
        try CoreJSON.decoder().decode(Body<Payload>.self, from: json).data
    }
}

extension CoreEvent {
    /// The event an SSE message carries, or `nil` for one without data. A `data:` that isn't an
    /// event throws.
    init?(_ message: ServerSentEvent) throws {
        guard let data = message.data else { return nil }
        self = .event(try Event(json: Data(data.utf8)))
    }
}

private struct Header: Decodable {
    let seq: Int
    let at: Date
    let kind: String
    let subject: String
}

private struct Body<Payload: Decodable>: Decodable {
    let data: Payload
}
