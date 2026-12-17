import AinkradKit
import AppKit
import Foundation
import Network
import Testing

@testable import AinkradMac

/// What the Terminals tests share: a model on one made-up machine with its terminals, the attach socket's frames, and
/// a wait that polls with a bound instead of sleeping a fixed time.
@MainActor
protocol TerminalFixtures {}

extension TerminalFixtures {
    var now: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    /// A Core nobody answers at: every call fails at once.
    var deadCore: CoreConnection { CoreConnection(endpoint: try! CoreEndpoint("http://127.0.0.1:9"), token: "t") }

    /// A model on `lab-box` (online), with `terminals` (a, b and c, running, by default).
    func model(
        core: CoreConnection? = nil, terminals: [Terminal]? = nil, projects: [Project] = []
    ) -> (TerminalsModel, Scratch) {
        let scratch = Scratch()
        let stores = CoreStores()
        stores.runners.load([
            Runner(
                id: "m1", name: "lab-box", platform: "linux-x86_64", online: true, agents: [], version: "1",
                lastSeenAt: now)
        ])
        stores.projects.load(projects)
        stores.terminals.load(terminals ?? [terminal("a", age: 30), terminal("b", age: 20), terminal("c", age: 10)])
        return (TerminalsModel(stores: stores, defaults: scratch.defaults) { core }, scratch)
    }

    /// A terminal on `lab-box`; an ended one exited with 3.
    func terminal(
        _ id: String, age: TimeInterval, state: Terminal.StatePayload = .running,
        folder: Components.Schemas.TerminalFolder = .init(kind: .home), line: String? = nil
    ) -> Terminal {
        Terminal(
            id: id, runnerId: "m1", folder: folder, title: id, state: state, lastLine: line,
            reason: state == .ended ? .exited : nil, exitCode: state == .ended ? 3 : nil,
            createdAt: now.addingTimeInterval(-age), updatedAt: now)
    }

    // MARK: The attach socket's frames

    func output(_ offset: UInt64, _ text: String) -> TerminalMessage {
        .binary(Data((0..<8).reversed().map { UInt8(truncatingIfNeeded: offset >> ($0 * 8)) }) + Data(text.utf8))
    }
    func size(_ cols: Int, _ rows: Int, mine: Bool) -> TerminalMessage {
        .text(#"{"t":"size","cols":\#(cols),"rows":\#(rows),"mine":\#(mine)}"#)
    }
    func live(_ offset: UInt64) -> TerminalMessage { .text(#"{"t":"live","offset":\#(offset)}"#) }

    /// Waits until `done`, looking every few milliseconds for at most two seconds; records a timeout.
    func until(_ done: @MainActor () async -> Bool) async throws {
        for _ in 0..<1000 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("timed out")
    }
}

/// An engine that records what it draws and its layout modes and, like a real emulator, answers a query in what it
/// draws.
@MainActor
final class FakeEngine: TerminalEngine {
    let view = NSView()
    var onInput: ((Data, Bool) -> Void)?
    var onFit: ((Int, Int) -> Void)?
    var onBell: (() -> Void)?
    var onEnd: (() -> Void)?
    var hasRealFrame = true
    var size: (cols: Int, rows: Int) = (100, 30)
    var fullScreenProgram: Bool { false }
    private(set) var fed: [(data: Data, history: Bool)] = []
    private(set) var modes: [TerminalLayoutMode] = []
    var mode: TerminalLayoutMode { modes.last ?? .fill }

    func apply(_ style: TerminalStyle) {}
    func feed(_ data: Data, history: Bool) {
        fed.append((data, history))
        // A real surface drops the answer while it draws history (`TerminalSurface.replaying`).
        if !history, data == Data("\u{1b}[c".utf8) { onInput?(Data("ANSWER".utf8), false) }
    }
    func reset() {}
    func layoutMode(_ mode: TerminalLayoutMode) { modes.append(mode) }
    func layoutNow() {}
    func focus() {}
}

/// Hands out its sockets in order, then refuses.
actor ScriptedSockets {
    private var sockets: [ScriptedSocket]
    init(_ sockets: [ScriptedSocket]) { self.sockets = sockets }
    func next() throws -> any TerminalSocket {
        guard !sockets.isEmpty else { throw URLError(.cannotConnectToHost) }
        return sockets.removeFirst()
    }
}

/// Delivers its messages, then closes (or, `holdOpen`, waits until closed); keeps what the app sent.
actor ScriptedSocket: TerminalSocket {
    private var inbound: [TerminalMessage]
    private let holdOpen: Bool
    private var closed = false
    private(set) var sent: [TerminalMessage] = []

    init(_ inbound: [TerminalMessage], holdOpen: Bool = false) {
        self.inbound = inbound
        self.holdOpen = holdOpen
    }

    var inputs: [Data] { sent.compactMap { if case .binary(let d) = $0 { d } else { nil } } }
    var texts: [String] { sent.compactMap { if case .text(let t) = $0 { t } else { nil } } }
    var closeCode: Int { 1006 }

    func send(_ message: TerminalMessage) { sent.append(message) }

    func receive() async throws -> TerminalMessage {
        while inbound.isEmpty, holdOpen, !closed { try await Task.sleep(for: .milliseconds(2)) }
        guard !inbound.isEmpty, !closed else { throw URLError(.networkConnectionLost) }
        return inbound.removeFirst()
    }

    nonisolated func close() { Task { await shut() } }
    private func shut() { closed = true }
}

extension TerminalFixtures {
    /// Three machines, one of them offline, for the list's rules.
    var listMachines: [TerminalMachine] {
        [
            TerminalMachine(id: "m1", name: "studio-mac", online: true, isMac: true),
            TerminalMachine(id: "m2", name: "lab-box", online: true, isMac: false),
            TerminalMachine(id: "m3", name: "build-box", online: false, isMac: false),
        ]
    }

    /// A terminal as the list shows it.
    func item(
        _ id: String, _ machine: String, _ title: String, state: TerminalState = .running, line: String = "",
        age: TimeInterval = 0, folder: TerminalFolder = .home
    ) -> TerminalItem {
        TerminalItem(
            id: id, machineID: machine, title: title, folder: folder, branch: nil, state: state, lastLine: line,
            error: nil, startedAt: now.addingTimeInterval(-age))
    }

    /// A model on the list's three machines: a and b on studio-mac, c on lab-box (the rail's order).
    func railModel() -> (TerminalsModel, Scratch) {
        let scratch = Scratch()
        let stores = CoreStores()
        stores.runners.load(
            listMachines.map {
                Runner(
                    id: $0.id, name: $0.name, platform: $0.isMac ? "macos-arm64" : "linux-x86_64", online: $0.online,
                    agents: [], version: "1", lastSeenAt: now)
            })
        func t(_ id: String, _ runner: String, _ age: TimeInterval) -> Terminal {
            Terminal(
                id: id, runnerId: runner, folder: .init(kind: .home), title: id, state: .running,
                createdAt: now.addingTimeInterval(-age), updatedAt: now)
        }
        stores.terminals.load([t("a", "m1", 30), t("b", "m1", 20), t("c", "m2", 10)])
        return (TerminalsModel(stores: stores, defaults: scratch.defaults) { nil }, scratch)
    }
}

/// Pictures of screens for a look: written to /tmp only when asked (`AINKRAD_SNAPSHOTS=1`; for `ak test mac`,
/// `TEST_RUNNER_AINKRAD_SNAPSHOTS=1`), so a plain test run writes nothing.
@MainActor
enum Snapshots {
    nonisolated static var on: Bool { ProcessInfo.processInfo.environment["AINKRAD_SNAPSHOTS"] != nil }

    /// Draws `view` in an off-screen window, once two drawings in a row agree (rows that rise in have landed), looking
    /// every 50 ms for at most three seconds.
    static func render(
        _ view: NSView, size: CGSize, appearance: NSAppearance.Name = .darkAqua
    ) async throws -> NSBitmapImageRep {
        view.appearance = NSAppearance(named: appearance)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        defer { window.close() }
        var last: Data?
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(50))
            view.layoutSubtreeIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let now = rep.tiffRepresentation
            if now == last { return rep }
            last = now
        }
        Issue.record("the picture never settled")
        return try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    }

    /// Writes `/tmp/ainkrad-<name>.png`, when asked.
    static func save(_ rep: NSBitmapImageRep, as name: String) throws {
        guard on else { return }
        try rep.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: "/tmp/ainkrad-\(name).png"))
    }
}

/// A one-connection WebSocket server that sends its frames, then stays quiet (no automatic pong, as Core).
final class FrameServer: @unchecked Sendable {
    // @unchecked: the stored properties are `let`s; what the app sent is kept behind `lock`.
    private let listener: NWListener
    private let frames: [TerminalMessage]
    private let queue = DispatchQueue(label: "frame-server")
    private let lock = NSLock()
    private var got: [TerminalMessage] = []

    /// What the app sent, in order.
    var received: [TerminalMessage] { lock.withLock { got } }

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

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [self] data, context, _, error in
            let ws =
                context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if let data, let ws {
                let message: TerminalMessage? =
                    switch ws.opcode {
                    case .binary: .binary(data)
                    case .text: .text(String(decoding: data, as: UTF8.self))
                    default: nil
                    }
                if let message { lock.withLock { got.append(message) } }
            }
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
        let context = NWConnection.ContentContext(
            identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
        connection.send(
            content: data, contentContext: context, isComplete: true,
            completion: .contentProcessed { [self] _ in send(Array(frames.dropFirst()), on: connection) })
    }
}
