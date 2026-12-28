import Foundation
import HTTPTypes
import OpenAPIRuntime

/// Turns every non-2xx response into a thrown ``CoreError``, so callers handle failures in one
/// place instead of matching each operation's error cases.
struct ErrorMapping: ClientMiddleware {
    /// Error bodies are one short sentence; anything bigger isn't one.
    private static let maxBodyBytes = 64 * 1024
    /// A note's overlap holds the current note and the text sent: two bodies of up to 1 MB each.
    private static let maxConflictBytes = 3 * 1024 * 1024
    private static let noteSave = "updateNote"

    func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let (response, responseBody) = try await next(request, body, baseURL)
        guard response.status.kind != .successful else { return (response, responseBody) }
        var data = Data()
        // A note save's overlap is an answer the app acts on (both texts, to pick from), not a failure: its 409 goes
        // on to the generated client, which reads it as `UpdateNote.Output.conflict`. Its body carries two whole notes.
        let limit = operationID == Self.noteSave ? Self.maxConflictBytes : Self.maxBodyBytes
        if let responseBody { data = (try? await Data(collecting: responseBody, upTo: limit)) ?? data }
        if operationID == Self.noteSave, response.status.code == 409,
            (try? JSONDecoder().decode(ConflictProbe.self, from: data)) != nil
        {
            return (response, HTTPBody(data))
        }
        throw CoreError(status: response.status.code, body: data)
    }
}

extension CoreError {
    /// The error for a failed response: its `{"error": {code, message, fields}}` body, read the
    /// way contracts §Errors defines it.
    init(status: Int, body: Data) {
        guard let error = try? JSONDecoder().decode(Envelope.self, from: body).error else {
            self = status == 401 ? .unauthenticated : .unexpected(status: status)
            return
        }
        switch error.code {
        case "unauthenticated": self = .unauthenticated
        case "not_found": self = .notFound(message: error.message)
        case "conflict": self = .conflict(message: error.message)
        case "cursor_expired": self = .cursorExpired
        case "invalid": self = .invalid(message: error.message, fields: error.fields ?? [:])
        case "rate_limited": self = .rateLimited(message: error.message)
        case "runner_offline": self = .runnerOffline(message: error.message)
        case "runner_timeout": self = .runnerTimeout(message: error.message)
        // `bad_request` means this build sent a malformed body: nothing the user can act on.
        default: self = .unexpected(status: status)
        }
    }

    /// The error a generated-client call threw, unwrapped from the runtime's `ClientError`. That
    /// wrapper describes the request with its headers, so it must never reach a log: it would
    /// carry the token.
    init(_ error: any Error) {
        let cause = (error as? ClientError)?.underlyingError ?? error
        switch cause {
        case let core as CoreError: self = core
        case is URLError: self = .unreachable
        default: self = .unexpected(status: nil)
        }
    }
}

private struct Envelope: Decodable {
    struct Body: Decodable {
        let code: String
        let message: String
        let fields: [String: [String]]?
    }
    let error: Body
}

/// Just enough of a `NoteConflict` to tell it from a plain 409 error.
private struct ConflictProbe: Decodable {
    struct Conflict: Decodable {
        let baseVersion: Int
        enum CodingKeys: String, CodingKey { case baseVersion = "base_version" }
    }
    let conflict: Conflict
}
