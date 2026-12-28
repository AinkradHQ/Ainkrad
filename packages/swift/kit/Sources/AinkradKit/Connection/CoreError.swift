/// Why a call to Core failed, in the terms the app acts on (contracts §Errors). The token never
/// appears in one, so any of them may be logged.
public enum CoreError: Error, Equatable, Sendable {
    /// Core couldn't be reached: offline, wrong address, or the connection dropped.
    case unreachable
    /// Core speaks a different `api` than this build: the app shows "Update Core".
    case incompatible(coreAPI: Int)
    /// The token is missing or was revoked (401): the app pairs again.
    case unauthenticated
    /// The thing asked for doesn't exist (404).
    case notFound(message: String)
    /// Its current state doesn't allow it, like answering an ended session (409).
    case conflict(message: String)
    /// The event cursor is older than retention (410): reload state and start over.
    case cursorExpired
    /// Validation failed (422): `fields` maps a field name to what is wrong with it.
    case invalid(message: String, fields: [String: [String]])
    /// Too many tries (429); wait before trying again.
    case rateLimited(message: String)
    /// The session's machine isn't connected (503).
    case runnerOffline(message: String)
    /// The machine is connected but didn't answer in time (504).
    case runnerTimeout(message: String)
    /// Any other failure: a status or body this build doesn't expect. A bug on one side.
    case unexpected(status: Int?)
}
