import Foundation

/// One open attach socket. The live one is a `URLSessionWebSocketTask`; tests script one.
public protocol TerminalSocket: Sendable {
    func send(_ message: TerminalMessage) async throws
    /// The next message; throws when the socket closed.
    func receive() async throws -> TerminalMessage
    /// Why it closed (a WebSocket close code), once it has; 0 before.
    var closeCode: Int { get async }
    func close()
}

/// Opening the attach socket failed for good: Core doesn't know the terminal (404) or it ended (409), so reconnecting
/// can't help.
public struct TerminalGone: Error, Equatable {
    public init() {}
}

/// Core refused the attach because the terminal's machine is offline (503): try again later.
public struct TerminalMachineOffline: Error, Equatable {
    public init() {}
}

/// What an attachment tells the screen, in order.
public enum TerminalEvent: Equatable, Sendable {
    /// Attached (again). `resumed`: an earlier attach of this object dropped and this one carries on from its offset.
    case attached(resumed: Bool)
    /// Bytes to draw. `history`: Core's replay of what was printed before this attach, so the emulator must not
    /// answer the questions in it.
    case output(Data, history: Bool)
    /// Clear the screen: the ring moved past where this one stood, and all of it follows from `offset`.
    case reset(offset: UInt64)
    /// The replay is over; output from `offset` on is live.
    case live(offset: UInt64)
    /// `mine` false: another device typed last, and the terminal keeps its size.
    case size(cols: Int, rows: Int, mine: Bool)
    /// The link dropped; the next try starts after `wait`. `machineOffline`: Core said the machine went away (4002).
    case reconnecting(wait: Duration, machineOffline: Bool)
    case exited(TerminalExit)
    /// Core doesn't know the terminal any more.
    case gone
}

/// Where the screen stands in the terminal's output, by absolute byte offset: what to ask for on a reconnect (`next`),
/// and which part of a frame is new. Pure, so the rules are tested alone.
public struct TerminalCursor: Equatable, Sendable {
    /// The first byte not drawn yet: `after=` on the next attach.
    public private(set) var next: UInt64 = 0

    public init() {}

    /// The ring jumped: drawing starts again at `offset`.
    public mutating func reset(to offset: UInt64) { next = offset }

    /// The part of a frame at `offset` not drawn yet. A frame that overlaps what was drawn (a resend after a reconnect)
    /// loses its old head; one wholly drawn gives nothing. A gap (bytes the ring no longer has) is drawn from its start.
    public mutating func take(offset: UInt64, bytes: Data) -> Data {
        let end = offset + UInt64(bytes.count)
        guard end > next else { return Data() }
        let fresh = Data(bytes.suffix(Int(end - max(offset, next))))
        next = end
        return fresh
    }
}

/// One screen's link to one terminal: opens the attach socket after the last byte drawn, feeds `onEvent` on the main
/// actor, and reconnects with backoff (0.5 s doubling to 8 s) until it is detached, the terminal ends or is gone.
/// Typing is cut into frames of at most 32 KiB and paced under Core's 256 KiB/s input cap, so a large paste arrives
/// whole.
///
/// A terminal on this computer's own machine also gets `local`: once Core's replay is over, a second socket to the
/// machine itself streams the same output (each byte drawn once, whichever copy comes first) and takes the typing,
/// so a key's echo never crosses the internet. Sizes and claims still go to Core, which still sees all output.
@MainActor
public final class TerminalAttachment {
    public typealias Opener = @Sendable (_ after: UInt64) async throws -> any TerminalSocket

    /// Every event, on the main actor.
    public var onEvent: (TerminalEvent) -> Void = { _ in }
    public private(set) var cursor = TerminalCursor()
    /// How many times it tried to open the socket, and why the last try or link failed: for diagnosis.
    public private(set) var attempts = 0
    public private(set) var lastError: String?

    private let open: Opener
    private let openLocal: Opener?
    /// The local socket while it is up: typing goes there.
    private var localSocket: (any TerminalSocket)?
    private var localLoop: Task<Void, Never>?
    /// A local socket that won't open this many times in a row stays closed until Core reconnects.
    static let localTries = 3
    private let sleep: @Sendable (Duration) async throws -> Void
    private let backoff = Backoff(min: .milliseconds(500), max: .seconds(8), stableFor: .seconds(30))
    private var socket: (any TerminalSocket)?
    private var loop: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    /// Bumped for each writer and each reconnect: a writer whose token is old stops.
    private var writerToken = 0
    /// Loops running now (tests wait for a replaced one to finish).
    private(set) var loops = 0
    private var outbox: [TerminalMessage] = []
    private var finished = false
    private var attachedOnce = false
    /// Bumped by `retryNow`, so a loop it replaced stops at its next step.
    private var generation = 0
    /// Core replays from `after` first, then sends `live`: output before it is history.
    private var replaying = false

    /// The largest input frame sent (Core takes up to 64 KiB), and how much input goes per second (its cap is 256 KiB).
    static let frameLimit = 32 * 1024
    static let perSecond = 160 * 1024
    /// The widest or tallest terminal Core takes, in cells (contracts: `MAX_CELLS`).
    static let mostCells = 1000

    public init(
        open: @escaping Opener, local: Opener? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.open = open
        openLocal = local
        self.sleep = sleep
    }

    public func start() {
        guard loop == nil, !finished else { return }
        loop = Task { await run() }
    }

    /// Reconnecting: try at once instead of after the wait ("Try Now").
    public func retryNow() {
        guard !finished, socket == nil, loop != nil else { return }
        generation += 1
        loop?.cancel()
        loop = Task { await run() }
    }

    /// Closes the link here; the terminal keeps running on its machine.
    public func detach() {
        finished = true
        stopLocal()
        loop?.cancel()
        writer?.cancel()
        socket?.close()
        socket = nil
        outbox.removeAll()
    }

    /// Closes the socket but keeps where it stood: `start()` carries on from there, as a reconnect does. For a screen
    /// that left view, so Core stops counting it as watched (and can close it when idle).
    public func rest() {
        guard !finished else { return }
        generation += 1
        detach()
        loop = nil
        writer = nil
        finished = false
    }

    /// Typed or pasted bytes; dropped while the link is down (nothing would read them).
    public func send(_ bytes: Data) {
        guard socket != nil else { return }
        guard !bytes.isEmpty else { return }
        var at = bytes.startIndex
        repeat {
            let end = bytes.index(at, offsetBy: Self.frameLimit, limitedBy: bytes.endIndex) ?? bytes.endIndex
            outbox.append(.binary(Data(bytes[at..<end])))
            at = end
        } while at < bytes.endIndex
        drain()
    }

    /// "Take It Back": this screen's size applies now, as if it had typed.
    public func claim() {
        guard socket != nil else { return }
        outbox.append(TerminalWire.claim)
        drain()
    }

    /// This screen's size. Core applies it at once when this socket typed last, else when it next types.
    public func resize(cols: Int, rows: Int) {
        guard socket != nil, cols > 0, rows > 0 else { return }
        outbox.append(TerminalWire.resize(cols: min(cols, Self.mostCells), rows: min(rows, Self.mostCells)))
        drain()
    }

    private func run() async {
        loops += 1
        defer { loops -= 1 }
        let generation = generation
        var failures = 0
        while !finished, !Task.isCancelled {
            var offline = false
            attempts += 1
            var opened: ContinuousClock.Instant?
            do {
                let socket = try await open(cursor.next)
                guard !finished, generation == self.generation else {
                    socket.close()
                    return
                }
                self.socket = socket
                opened = .now
                replaying = true
                onEvent(.attached(resumed: attachedOnce))
                attachedOnce = true
                do {
                    while true {
                        let message = try await socket.receive()
                        guard !finished, generation == self.generation else { return }
                        handle(message)
                        if finished { return }
                    }
                } catch {
                    let code = await socket.closeCode
                    offline = code == TerminalWire.closeOffline
                    lastError = "closed \(code): \(error)"
                }
            } catch is TerminalMachineOffline {
                offline = true
                lastError = "refused: machine offline"
            } catch is TerminalGone {
                // A loop "Try Now" replaced has nothing more to say.
                guard generation == self.generation else { return }
                lastError = "refused: gone"
                finished = true
                onEvent(.gone)
                return
            } catch {
                // Refused or unreachable: try again after the backoff.
                lastError = "open: \(error)"
            }
            // A loop "Try Now" replaced leaves the new connection alone.
            guard generation == self.generation else { return }
            stopLocal()
            socket?.close()
            socket = nil
            writer?.cancel()
            writer = nil
            writerToken += 1
            outbox.removeAll()
            guard !finished, !Task.isCancelled else { return }
            // A link that held for `stableFor` was healthy: the next try starts fast. A flapping one backs off.
            if let opened, ContinuousClock.now - opened >= backoff.stableFor { failures = 0 }
            let wait = backoff.wait(afterFailures: failures)
            failures += 1
            onEvent(.reconnecting(wait: wait, machineOffline: offline))
            try? await sleep(wait)
        }
    }

    private func handle(_ message: TerminalMessage) {
        guard let frame = TerminalWire.decode(message) else { return }
        switch frame {
        case .output(let offset, let bytes):
            let fresh = cursor.take(offset: offset, bytes: bytes)
            if !fresh.isEmpty { onEvent(.output(fresh, history: replaying)) }
        case .reset(let offset):
            cursor.reset(to: offset)
            onEvent(.reset(offset: offset))
        case .live(let offset):
            replaying = false
            onEvent(.live(offset: offset))
            startLocal()
        case .size(let cols, let rows, let mine):
            onEvent(.size(cols: cols, rows: rows, mine: mine))
        case .exit(let how):
            finished = true
            socket?.close()
            onEvent(.exited(how))
        }
    }

    /// Sends what is queued, at most `perSecond` bytes in any one second. One writer at a time: a writer a reconnect
    /// replaced stops at its next step and leaves the new one alone (it neither sends nor clears `writer`).
    private func drain() {
        guard writer == nil else { return }
        writerToken += 1
        let token = writerToken
        writer = Task {
            var windowStart = ContinuousClock.now
            var spent = 0
            while token == writerToken, !outbox.isEmpty, let socket, !Task.isCancelled {
                let message = outbox.removeFirst()
                // Typing goes to this computer's machine while its socket is up; it has no cap to pace under.
                if case .binary = message, let local = localSocket {
                    do {
                        try await local.send(message)
                        continue
                    } catch {
                        // Its loop notices and reopens it; this one goes through Core.
                        localSocket?.close()
                        localSocket = nil
                    }
                }
                let size = if case .binary(let data) = message { data.count } else { 0 }
                if ContinuousClock.now - windowStart >= .seconds(1) {
                    windowStart = .now
                    spent = 0
                }
                if spent + size > Self.perSecond, spent > 0 {
                    try? await sleep(.seconds(1) - (ContinuousClock.now - windowStart))
                    windowStart = .now
                    spent = 0
                }
                spent += size
                guard token == writerToken else { return }
                do { try await socket.send(message) } catch { socket.close() }
            }
            if token == writerToken { writer = nil }
        }
    }
}

extension TerminalAttachment {
    /// Opens the local socket from the cursor and keeps it open while Core's link holds: it feeds its output in as
    /// Core's is, and comes back after a drop. Gives up after `localTries` opens in a row fail, or at once if not
    /// local.
    private func startLocal() {
        guard let openLocal, localLoop == nil, !finished else { return }
        let generation = generation
        localLoop = Task {
            var failures = 0
            while !finished, generation == self.generation, socket != nil, failures < Self.localTries {
                // Only a socket that won't open counts against it; one that dropped is simply reopened.
                var opened = false
                do {
                    let local = try await openLocal(cursor.next)
                    guard !finished, generation == self.generation, socket != nil, !Task.isCancelled else {
                        local.close()
                        return
                    }
                    localSocket = local
                    failures = 0
                    opened = true
                    while true {
                        let message = try await local.receive()
                        guard !Task.isCancelled else { return }
                        // Only output: sizes, replays and endings are Core's to say.
                        if case .output = TerminalWire.decode(message) { handle(message) }
                    }
                } catch is TerminalNotLocal {
                    break
                } catch {
                    guard !Task.isCancelled else { return }
                    if !opened { failures += 1 }
                }
                localSocket?.close()
                localSocket = nil
                try? await sleep(.seconds(2))
            }
            if generation == self.generation { localLoop = nil }
        }
    }

    private func stopLocal() {
        localLoop?.cancel()
        localLoop = nil
        localSocket?.close()
        localSocket = nil
    }
}

/// The terminal isn't on this computer's machine (or that machine isn't running): no local socket.
public struct TerminalNotLocal: Error {
    public init() {}
}

extension CoreConnection {
    /// The attach socket for one terminal: `GET /api/terminals/{id}/attach?after=`, upgraded, with this device's token.
    /// Refused with 404 or 409 is `TerminalGone`; 503 is `TerminalMachineOffline`.
    public nonisolated func terminalOpener(_ id: String) -> TerminalAttachment.Opener {
        let endpoint = endpoint
        let token = token
        return { after in
            var parts = URLComponents(
                url: endpoint.apiURL.appending(path: "terminals/\(id)/attach"), resolvingAgainstBaseURL: false)
            parts?.scheme = endpoint.url.scheme == "https" ? "wss" : "ws"
            parts?.queryItems = [URLQueryItem(name: "after", value: String(after))]
            guard let url = parts?.url else { throw CoreError.unexpected(status: nil) }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let socket = WebSocket(URLSession.core.webSocketTask(with: request))
            try await socket.opened()
            return socket
        }
    }
}

#if os(macOS)
/// This computer's machine, as its `local.json` says (`packages/rust/runner/src/terminal/local.rs`): its id, and the
/// port and token it takes viewers on.
public enum TerminalLocal {
    /// The machine's state folder: `AINKRAD_MACHINE_DIR`, else `~/.ainkrad/machine`.
    public static var folder: URL {
        if let dir = ProcessInfo.processInfo.environment["AINKRAD_MACHINE_DIR"], !dir.isEmpty {
            return URL(filePath: dir)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ainkrad/machine")
    }

    /// The local socket for terminal `id`, when it runs on `machineID` and that is this computer's machine; else nil.
    /// The file is read again on each open: the port and token change when the machine restarts.
    public static func opener(_ id: String, machineID: String, folder: URL = folder) -> TerminalAttachment.Opener? {
        guard read(folder)?.deviceID == machineID else { return nil }
        return { after in
            guard let found = read(folder), found.deviceID == machineID else { throw TerminalNotLocal() }
            var parts = URLComponents()
            parts.scheme = "ws"
            parts.host = "127.0.0.1"
            parts.port = found.port
            parts.path = "/terminals/\(id)"
            parts.queryItems = [URLQueryItem(name: "after", value: String(after))]
            guard let url = parts.url else { throw TerminalNotLocal() }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(found.token)", forHTTPHeaderField: "Authorization")
            let socket = WebSocket(URLSession.core.webSocketTask(with: request))
            try await socket.opened()
            return socket
        }
    }

    struct Found: Decodable {
        let deviceID: String
        let port: Int
        let token: String

        enum CodingKeys: String, CodingKey {
            case deviceID = "device_id"
            case port, token
        }
    }

    static func read(_ folder: URL) -> Found? {
        guard let data = try? Data(contentsOf: folder.appending(path: "local.json")) else { return nil }
        return try? JSONDecoder().decode(Found.self, from: data)
    }
}
#endif

/// `URLSessionWebSocketTask` as a `TerminalSocket`.
private actor WebSocket: TerminalSocket {
    nonisolated let task: URLSessionWebSocketTask
    /// The first frame, read to prove the upgrade, handed out by the first `receive`.
    private var first: TerminalMessage?

    init(_ task: URLSessionWebSocketTask) {
        self.task = task
        task.maximumMessageSize = 1 << 21
        task.resume()
    }

    /// Waits for the upgrade by reading Core's first frame (always `size`). Not a ping: Core answers one only when it
    /// next writes, so a quiet terminal never would (the screen then stood at a bare cursor). Refused: 404 unknown and
    /// 409 ended are for good, 503 is an offline machine.
    func opened() async throws {
        do {
            first = Self.message(try await task.receive())
        } catch {
            switch (task.response as? HTTPURLResponse)?.statusCode {
            case 404, 409: throw TerminalGone()
            case 503: throw TerminalMachineOffline()
            default: throw error
            }
        }
    }

    func send(_ message: TerminalMessage) async throws {
        switch message {
        case .binary(let data): try await task.send(.data(data))
        case .text(let text): try await task.send(.string(text))
        }
    }

    func receive() async throws -> TerminalMessage {
        if let first {
            self.first = nil
            return first
        }
        return Self.message(try await task.receive())
    }

    private static func message(_ message: URLSessionWebSocketTask.Message) -> TerminalMessage {
        switch message {
        case .data(let data): .binary(data)
        case .string(let text): .text(text)
        @unknown default: .text("")
        }
    }

    var closeCode: Int { task.closeCode.rawValue }

    nonisolated func close() { task.cancel(with: .normalClosure, reason: nil) }
}
