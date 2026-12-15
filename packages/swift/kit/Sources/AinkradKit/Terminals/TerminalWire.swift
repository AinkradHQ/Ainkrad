import Foundation

/// One WebSocket message on the attach socket: binary or text.
public enum TerminalMessage: Equatable, Sendable {
    case binary(Data)
    case text(String)
}

/// What Core sends on `GET /terminals/{id}/attach?after=<offset>` (contracts: `attachTerminal`).
public enum TerminalFrame: Equatable, Sendable {
    /// Output starting at absolute byte `offset` (binary: 8 bytes of big-endian offset, then the bytes).
    case output(offset: UInt64, bytes: Data)
    /// `{"t":"size","cols","rows","mine"}`: on attach and whenever it changes. `mine` false: another device typed last.
    case size(cols: Int, rows: Int, mine: Bool)
    /// `{"t":"reset","offset"}`: the bytes asked for are gone; clear the screen, the whole ring follows from `offset`.
    case reset(offset: UInt64)
    /// `{"t":"live","offset"}`: the replay is over (sent even when nothing was replayed); what follows is live.
    case live(offset: UInt64)
    /// `{"t":"exit","reason","code"?,"signal"?,"error"?}`: the terminal ended; Core closes the socket after it.
    case exit(TerminalExit)
}

/// How a terminal ended (contracts: `Terminal.reason`, `exit_code`, `signal`).
public struct TerminalExit: Equatable, Sendable {
    /// `exited`, `ended`, `idle`, `machine_restarted` or `failed` (or a newer one, as sent).
    public let reason: String
    public let code: Int?
    public let signal: String?
    /// Why it couldn't start, for a person (reason `failed`).
    public let error: String?

    public init(reason: String, code: Int? = nil, signal: String? = nil, error: String? = nil) {
        self.reason = reason
        self.code = code
        self.signal = signal
        self.error = error
    }
}

/// The attach socket's frames, as `packages/rust/protocol/src/api/terminal.rs` writes them. On every attach Core sends
/// them in this order: size, a reset when needed, the replay, `live`, then live output.
enum TerminalWire {
    static let offsetLength = 8
    /// Close codes: this socket fell behind (attach again after the last byte), or the machine went offline.
    static let closeBehind = 4001
    static let closeOffline = 4002

    static func decode(_ message: TerminalMessage) -> TerminalFrame? {
        switch message {
        case .binary(let data):
            guard data.count >= offsetLength else { return nil }
            let offset = data.prefix(offsetLength).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return .output(offset: offset, bytes: Data(data.dropFirst(offsetLength)))
        case .text(let text):
            guard let event = try? JSONDecoder().decode(Event.self, from: Data(text.utf8)) else { return nil }
            switch event.t {
            case "size":
                guard let cols = event.cols, let rows = event.rows else { return nil }
                return .size(cols: cols, rows: rows, mine: event.mine ?? true)
            case "reset": return event.offset.map { .reset(offset: $0) }
            case "live": return event.offset.map { .live(offset: $0) }
            case "exit":
                return .exit(
                    TerminalExit(
                        reason: event.reason ?? "ended", code: event.code, signal: event.signal, error: event.error))
            default: return nil  // a frame this build doesn't know
            }
        }
    }

    static func resize(cols: Int, rows: Int) -> TerminalMessage {
        .text(#"{"t":"resize","cols":\#(cols),"rows":\#(rows)}"#)
    }

    /// "Take It Back": this socket's size applies now, as if it had typed.
    static let claim = TerminalMessage.text(#"{"t":"claim"}"#)

    private struct Event: Decodable {
        let t: String
        let cols: Int?
        let rows: Int?
        let mine: Bool?
        let offset: UInt64?
        let reason: String?
        let code: Int?
        let signal: String?
        let error: String?
    }
}
