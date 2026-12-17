import Foundation
import Network
import Testing

@testable import AinkradKit

/// The live attach socket against a local WebSocket server that, like Core's attach loop, never answers a ping on its
/// own: size, the replay, `live`, then live bytes must all reach the screen.
@MainActor
struct TerminalSocketTests {
    @Test func aQuietTerminalThatNeverAnswersPingsStillAttachesAndReplays() async throws {
        let server = try QuietServer(frames: [
            .text(#"{"t":"size","cols":120,"rows":34,"mine":false}"#),
            .binary(Data(repeating: 0, count: 8) + Data("hello\r\n".utf8)),
            .text(#"{"t":"live","offset":7}"#),
            .binary(Data([0, 0, 0, 0, 0, 0, 0, 7]) + Data("$ ".utf8)),
        ])
        let port = try await server.start()
        let core = CoreConnection(endpoint: try CoreEndpoint("http://127.0.0.1:\(port)"), token: "test")
        let attachment = TerminalAttachment(open: core.terminalOpener("trm_1"))
        var events: [TerminalEvent] = []
        attachment.onEvent = { events.append($0) }
        attachment.start()
        for _ in 0..<1000 where !events.contains(.output(Data("$ ".utf8), history: false)) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            events == [
                .attached(resumed: false), .size(cols: 120, rows: 34, mine: false),
                .output(Data("hello\r\n".utf8), history: true), .live(offset: 7),
                .output(Data("$ ".utf8), history: false),
            ])
        attachment.detach()
        server.stop()
    }
}

extension TerminalSocketTests {
    /// Core refuses the upgrade for an ended terminal (409) and an offline machine (503).
    @Test func aRefusedUpgradeIsGoneOrOffline() async throws {
        for (status, gone) in [(409, true), (503, false)] {
            let server = try RefusingServer(status: status)
            let port = try await server.start()
            let core = CoreConnection(endpoint: try CoreEndpoint("http://127.0.0.1:\(port)"), token: "test")
            let attachment = TerminalAttachment(
                open: core.terminalOpener("trm_1"), sleep: { _ in try await Task.sleep(for: .seconds(60)) })
            var events: [TerminalEvent] = []
            attachment.onEvent = { events.append($0) }
            attachment.start()
            for _ in 0..<1000 where events.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            if gone {
                #expect(events == [.gone], "\(status): \(attachment.lastError ?? "")")
            } else {
                #expect(
                    events.first.map { if case .reconnecting(_, true) = $0 { true } else { false } } == true,
                    "\(status): \(attachment.lastError ?? "")")
            }
            attachment.detach()
            server.stop()
        }
    }
}

/// Answers every connection with a plain HTTP status instead of upgrading.
private final class RefusingServer: @unchecked Sendable {
    // @unchecked: every stored property is a `let`; the listener's handlers run on `queue`.
    private let listener: NWListener
    private let status: Int
    private let queue = DispatchQueue(label: "refusing-server")

    init(status: Int) throws {
        listener = try NWListener(using: .tcp, on: .any)
        self.status = status
    }

    func start() async throws -> UInt16 {
        let reply = Data("HTTP/1.1 \(status) Refused\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        return try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: done.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error): done.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }
}

/// A one-connection WebSocket server that sends its frames and then stays quiet: no automatic pong.
private final class QuietServer: @unchecked Sendable {
    // @unchecked: every stored property is a `let`; the listener's handlers run on `queue`.
    private let listener: NWListener
    private let frames: [TerminalMessage]
    private let queue = DispatchQueue(label: "quiet-server")

    init(frames: [TerminalMessage]) throws {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = false
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: parameters, on: .any)
        self.frames = frames
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            receive(connection)
            send(frames, on: connection)
        }
        return try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: done.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error): done.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    /// Reads (and drops) what the app sends; a ping is read and never answered.
    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [self] _, _, _, error in
            if error == nil { receive(connection) }
        }
    }

    private func send(_ frames: [TerminalMessage], on connection: NWConnection) {
        guard let frame = frames.first else { return }
        let (data, opcode): (Data, NWProtocolWebSocket.Opcode) =
            switch frame {
            case .binary(let data): (data, .binary)
            case .text(let text): (Data(text.utf8), .text)
            }
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [metadata])
        connection.send(
            content: data, contentContext: context, isComplete: true,
            completion: .contentProcessed { [self] _ in send(Array(frames.dropFirst()), on: connection) })
    }
}
