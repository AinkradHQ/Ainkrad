import Foundation
import Testing

@testable import AinkradKit

/// The attach socket resumes by offset, keeps Core's replay apart from live output, reconnects, and paces input.
@MainActor
struct TerminalAttachmentTests {
    @Test func theCursorDropsWhatWasDrawn() {
        var cursor = TerminalCursor()
        #expect(cursor.take(offset: 0, bytes: Data("abcdef".utf8)) == Data("abcdef".utf8) && cursor.next == 6)
        // A resend that overlaps loses its old head; one wholly drawn gives nothing.
        #expect(cursor.take(offset: 4, bytes: Data("efgh".utf8)) == Data("gh".utf8) && cursor.next == 8)
        #expect(cursor.take(offset: 2, bytes: Data("cd".utf8)).isEmpty)
        cursor.reset(to: 20)
        #expect(cursor.take(offset: 20, bytes: Data("xy".utf8)) == Data("xy".utf8) && cursor.next == 22)
    }

    @Test func theReplayIsHistoryAndAReconnectCarriesOnAfterTheLastByte() async throws {
        let first = ScriptedSocket([size(80, 24, mine: true), output(0, "abc"), live(3), output(3, "de")])
        let second = ScriptedSocket([
            size(80, 24, mine: true), output(3, "defg"), live(7), output(7, "hi"), exit(#""reason":"exited","code":1"#),
        ])
        let opener = Opener([first, second])
        let attachment = TerminalAttachment(open: opener.open, sleep: { _ in })
        var events: [TerminalEvent] = []
        attachment.onEvent = { events.append($0) }
        attachment.start()
        try await until { events.last == .exited(TerminalExit(reason: "exited", code: 1)) }
        #expect(await opener.afters == [0, 5])
        // Waits are random within the backoff: only that one came matters here.
        let seen = events.map {
            if case .reconnecting = $0 { TerminalEvent.reconnecting(wait: .zero, machineOffline: false) } else { $0 }
        }
        #expect(
            seen == [
                .attached(resumed: false), .size(cols: 80, rows: 24, mine: true),
                .output(Data("abc".utf8), history: true), .live(offset: 3), .output(Data("de".utf8), history: false),
                .reconnecting(wait: .zero, machineOffline: false),
                .attached(resumed: true), .size(cols: 80, rows: 24, mine: true),
                .output(Data("fg".utf8), history: true), .live(offset: 7),
                .output(Data("hi".utf8), history: false),
                .exited(TerminalExit(reason: "exited", code: 1)),
            ])
    }

    @Test func aResetClearsAnOfflineMachineIsSaidAndAGoneTerminalStopsTrying() async throws {
        let socket = ScriptedSocket([size(100, 30, mine: false), reset(10), output(10, "xy")], closeCode: 4002)
        let opener = Opener([socket], thenGone: true)
        let attachment = TerminalAttachment(open: opener.open, sleep: { _ in })
        var events: [TerminalEvent] = []
        attachment.onEvent = { events.append($0) }
        attachment.start()
        try await until { events.last == .gone }
        #expect(events.contains(.reset(offset: 10)) && events.contains(.size(cols: 100, rows: 30, mine: false)))
        #expect(events.contains { if case .reconnecting(_, true) = $0 { true } else { false } })
        #expect(await opener.afters == [0, 12])
    }

    @Test func aRefusedAttachForAnOfflineMachineIsSaidAndRetried() async throws {
        let opener = Opener([ScriptedSocket([size(80, 24, mine: true)])], refuseFirst: TerminalMachineOffline())
        let attachment = TerminalAttachment(open: opener.open, sleep: { _ in })
        var events: [TerminalEvent] = []
        attachment.onEvent = { events.append($0) }
        attachment.start()
        try await until { events.contains(.size(cols: 80, rows: 24, mine: true)) }
        #expect(events.first.map { if case .reconnecting(_, true) = $0 { true } else { false } } == true)
        attachment.detach()
    }

    /// The stored title is never a shell title: once the stream cleared one, a REST answer's stale one doesn't return.
    @Test func aClearedShellTitleShowsTheStoredTitle() {
        let lines = TerminalLines()
        let at = Date(timeIntervalSince1970: 0)
        let terminal = Terminal(
            id: "t", runnerId: "m", folder: .init(kind: .home), title: "Home", shellTitle: "vim notes.md",
            state: .running,
            createdAt: at, updatedAt: at)
        lines.seed([terminal])
        #expect(lines.title("t") == "vim notes.md")
        lines.apply(.init(id: "t", text: "ok", shellTitle: nil))
        lines.seed([terminal])
        #expect(lines.title("t") == nil)
    }

    @Test func theLinesStreamCarriesTheShellTitleOverTheGivenOne() {
        let lines = TerminalLines()
        lines.apply(.init(id: "t", text: "ok", shellTitle: "vim notes.md"))
        #expect(lines["t"] == "ok" && lines.title("t") == "vim notes.md")
        // Both values in every event: no title means back to the given name; no text keeps the last line.
        lines.apply(.init(id: "t", text: nil, shellTitle: nil))
        #expect(lines["t"] == "ok" && lines.title("t") == nil)
    }

    /// Usage stays until the machine says a new one; the last output moves the row's time only by half minutes.
    @Test func usageKeepsItsLastValuesAndActivityMovesByHalfMinutes() {
        let lines = TerminalLines()
        let at = Date(timeIntervalSince1970: 1_000)
        lines.apply(.init(id: "t", cpu: 40, memoryMb: 120, outputAt: at))
        lines.apply(.init(id: "t", cpu: 3, outputAt: at.addingTimeInterval(10)))
        #expect(lines.usage("t") == TerminalUsage(cpu: 3, memoryMB: 120, activeAt: at))
        lines.apply(.init(id: "t", outputAt: at.addingTimeInterval(30)))
        #expect(lines.usage("t")?.activeAt == at.addingTimeInterval(30))
        lines.reset()
        #expect(lines.usage("t") == nil)
    }

    /// A screen that left view closes its socket; back in view, it carries on from where it stood.
    @Test func aRestedLinkCarriesOnFromWhereItStood() async throws {
        let opener = Opener([
            ScriptedSocket([size(80, 24, mine: true), output(0, "hello"), live(5)], holdOpen: true),
            ScriptedSocket([size(80, 24, mine: true), live(5)], holdOpen: true),
        ])
        let attachment = TerminalAttachment(open: opener.open, sleep: { _ in })
        var events: [TerminalEvent] = []
        attachment.onEvent = { events.append($0) }
        attachment.start()
        try await until { events.contains(.live(offset: 5)) }
        attachment.rest()
        events.removeAll()
        attachment.start()
        try await until { events.contains(.live(offset: 5)) }
        #expect(events.first == .attached(resumed: true))
        #expect(await opener.afters == [0, 5])
        attachment.detach()
    }

    /// Paused comes from the machine's job control, in every event, and a new stream forgets what the last said.
    @Test func pausedFollowsTheStreamAndANewStreamStartsClean() {
        let lines = TerminalLines()
        lines.apply(.init(id: "t", text: "╰─ ─╯", shellTitle: "vim", paused: true))
        #expect(lines.isPaused("t"))
        lines.apply(.init(id: "t", text: "64 bytes", shellTitle: "vim"))
        #expect(!lines.isPaused("t"))
        lines.apply(.init(id: "t", text: "x", shellTitle: "vim", paused: true))
        lines.reset()
        #expect(!lines.isPaused("t") && lines.title("t") == nil && lines["t"] == nil)
    }

    @Test func tryNowKeepsTheFreshConnectionAndAFlappingLinkBacksOff() async throws {
        // Unreachable once, then a socket that stays open: Try Now during the wait must not have it closed.
        let fresh = ScriptedSocket([size(80, 24, mine: true)], holdOpen: true)
        let opener = Opener([fresh], refuseFirst: URLError(.cannotConnectToHost))
        let attachment = TerminalAttachment(open: opener.open, sleep: { _ in try await Task.sleep(for: .seconds(60)) })
        var events: [TerminalEvent] = []
        attachment.onEvent = { events.append($0) }
        attachment.start()
        try await until { events.contains { if case .reconnecting = $0 { true } else { false } } }
        attachment.retryNow()
        try await until { events.contains(.size(cols: 80, rows: 24, mine: true)) }
        // The replaced loop has run to its end: only the new one is left, and its socket is still open.
        try await until { attachment.loops == 1 }
        #expect(await !fresh.isClosed)
        attachment.detach()

        // Every socket drops at once: the waits grow instead of starting over.
        let flapping = Opener((0..<4).map { _ in ScriptedSocket([size(80, 24, mine: true)]) })
        let flaps = TerminalAttachment(open: flapping.open, sleep: { _ in })
        var waits: [Duration] = []
        flaps.onEvent = { if case .reconnecting(let wait, _) = $0 { waits.append(wait) } }
        flaps.start()
        try await until { waits.count >= 4 }
        flaps.detach()
        #expect(waits[3] > waits[0] && waits[3] >= .seconds(2))
    }

    @Test func aReconnectMidPasteSendsTheNextBytesInOrderOnTheNewSocketWithOneWriter() async throws {
        // Pacing and backoff waits hold until the gate opens: the paste stops mid-way, the link drops, Try Now
        // reconnects, then new typing goes while the old writer is still parked.
        let gate = Gate()
        let first = ScriptedSocket([size(80, 24, mine: true)], holdOpen: true)
        let second = ScriptedSocket([size(80, 24, mine: true)], holdOpen: true)
        let opener = Opener([first, second])
        let attachment = TerminalAttachment(open: opener.open, sleep: { _ in await gate.wait() })
        var sizes = 0
        var dropped = false
        attachment.onEvent = {
            if case .size = $0 { sizes += 1 }
            if case .reconnecting = $0 { dropped = true }
        }
        attachment.start()
        try await until { sizes == 1 }
        attachment.send(Data(repeating: 65, count: 200 * 1024))
        // 160 KiB go, then the writer waits for the next second.
        try await until { await first.sent.count == 5 }
        await first.drop()
        try await until { dropped }
        attachment.retryNow()
        try await until { sizes == 2 }
        for byte in ["1", "2", "3"] { attachment.send(Data(byte.utf8)) }
        try await until { await second.sent.count == 3 }
        await gate.open()
        try await until { attachment.loops == 1 }
        #expect(await second.sent == ["1", "2", "3"].map { .binary(Data($0.utf8)) })
        #expect(await first.sent.count == 5)
        attachment.detach()
    }

    @Test func aBigPasteIsCutIntoFramesAndTheSizeGoesAsText() async throws {
        let socket = ScriptedSocket([], holdOpen: true)
        let attachment = TerminalAttachment(open: Opener([socket]).open, sleep: { _ in })
        var attached = false
        attachment.onEvent = { if case .attached = $0 { attached = true } }
        attachment.start()
        try await until { attached }
        attachment.send(Data(repeating: 65, count: 70 * 1024))
        attachment.resize(cols: 100, rows: 30)
        attachment.claim()
        try await until { await socket.sent.count == 5 }
        let sent = await socket.sent
        let sizes = sent.prefix(3).map { if case .binary(let d) = $0 { d.count } else { -1 } }
        #expect(sizes.allSatisfy { $0 > 0 && $0 <= TerminalAttachment.frameLimit } && sizes.reduce(0, +) == 70 * 1024)
        #expect(sent[3] == .text(#"{"t":"resize","cols":100,"rows":30}"#) && sent[4] == .text(#"{"t":"claim"}"#))
        attachment.detach()
    }

    @Test func aLocalSocketDrawsAndTypesOnceCoreIsLiveAndCoreTakesOverWhenItDrops() async throws {
        let core = ScriptedSocket([size(80, 24, mine: true), live(0)], holdOpen: true)
        let local = ScriptedSocket([output(0, "abc"), size(1, 1, mine: false)], holdOpen: true)
        let locals = Opener([local])
        let attachment = TerminalAttachment(open: Opener([core]).open, local: locals.open, sleep: { _ in })
        var events: [TerminalEvent] = []
        attachment.onEvent = { events.append($0) }
        attachment.start()
        try await until { events.contains(.output(Data("abc".utf8), history: false)) }
        #expect(await locals.afters == [0])
        attachment.send(Data("x".utf8))
        try await until { await local.sent == [.binary(Data("x".utf8))] }
        #expect(await core.sent.isEmpty)
        // Only Core says sizes.
        #expect(!events.contains(.size(cols: 1, rows: 1, mine: false)))
        // The local socket drops and won't reopen: typing goes to Core.
        await local.drop()
        try await until { await locals.afters.count == 1 + TerminalAttachment.localTries }
        attachment.send(Data("y".utf8))
        try await until { await core.sent == [.binary(Data("y".utf8))] }
        attachment.detach()
    }

    @Test func typingLocallyClaimsTheSizeBackFromCoreOnce() async throws {
        let core = ScriptedSocket([size(80, 24, mine: false), live(0)], holdOpen: true)
        let local = ScriptedSocket([output(0, "")], holdOpen: true)
        let locals = Opener([local])
        let attachment = TerminalAttachment(open: Opener([core]).open, local: locals.open, sleep: { _ in })
        attachment.start()
        try await until { await locals.afters == [0] }
        attachment.send(Data("x".utf8))
        attachment.send(Data("y".utf8))
        try await until { await local.sent.count == 2 }
        // Core never sees the typing, so it hears this screen took the size back, once.
        #expect(await core.sent == [TerminalWire.claim])
        attachment.detach()
    }

    @Test func notLocalOrOutputPastTheCursorStopsTheLocalSocketWithoutRetries() async throws {
        for local in [Opener([], refuseFirst: TerminalNotLocal()), Opener([ScriptedSocket([output(5, "zz")])])] {
            let core = ScriptedSocket([size(80, 24, mine: true), live(0)], holdOpen: true)
            let attachment = TerminalAttachment(open: Opener([core]).open, local: local.open, sleep: { _ in })
            var events: [TerminalEvent] = []
            attachment.onEvent = { events.append($0) }
            attachment.start()
            try await until { await local.afters == [0] }
            try await Task.sleep(for: .milliseconds(50))
            #expect(await local.afters == [0])
            #expect(!events.contains { if case .output = $0 { true } else { false } })
            attachment.send(Data("x".utf8))
            try await until { await core.sent == [.binary(Data("x".utf8))] }
            attachment.detach()
        }
    }

    #if os(macOS)
    @Test func theLocalFileNamesItsMachineAndAnotherMachineIsNotLocal() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Asked before the machine wrote its file: the opener still exists, and says not local for now.
        let open = TerminalLocal.opener("trm_1", machineID: "m1", folder: folder)
        await #expect(throws: TerminalNotLocal.self) { _ = try await open(0) }
        try Data(#"{"device_id":"m1","port":4321,"token":"t"}"#.utf8).write(to: folder.appending(path: "local.json"))
        let found = try #require(TerminalLocal.read(folder))
        #expect(found.deviceID == "m1" && found.port == 4321 && found.token == "t")
        let other = TerminalLocal.opener("trm_1", machineID: "m2", folder: folder)
        await #expect(throws: TerminalNotLocal.self) { _ = try await other(0) }
    }
    #endif

    @Test func framesDecodeAsCoreSendsThem() {
        #expect(
            TerminalWire.decode(.binary(Data([0, 0, 0, 0, 0, 0, 1, 2]) + Data("hi".utf8)))
                == .output(offset: 258, bytes: Data("hi".utf8)))
        #expect(TerminalWire.decode(.binary(Data([1, 2]))) == nil)
        #expect(
            TerminalWire.decode(.text(#"{"t":"exit","reason":"exited","signal":"KILL"}"#))
                == .exit(TerminalExit(reason: "exited", signal: "KILL")))
        #expect(
            TerminalWire.decode(.text(#"{"t":"exit","reason":"machine_restarted"}"#))
                == .exit(TerminalExit(reason: "machine_restarted")))
        #expect(TerminalWire.decode(.text(#"{"t":"live","offset":9}"#)) == .live(offset: 9))
        #expect(
            TerminalWire.decode(.text(#"{"t":"exit","reason":"failed","error":"No such folder: ~/gone"}"#))
                == .exit(TerminalExit(reason: "failed", error: "No such folder: ~/gone")))
        #expect(TerminalWire.decode(.text(#"{"t":"something_new"}"#)) == nil)
    }

    // MARK: Frames

    private func output(_ offset: UInt64, _ text: String) -> Step {
        .message(
            .binary(Data((0..<8).reversed().map { UInt8(truncatingIfNeeded: offset >> ($0 * 8)) }) + Data(text.utf8)))
    }
    private func size(_ cols: Int, _ rows: Int, mine: Bool) -> Step {
        .message(.text(#"{"t":"size","cols":\#(cols),"rows":\#(rows),"mine":\#(mine)}"#))
    }
    private func live(_ offset: UInt64) -> Step { .message(.text(#"{"t":"live","offset":\#(offset)}"#)) }
    private func reset(_ offset: UInt64) -> Step { .message(.text(#"{"t":"reset","offset":\#(offset)}"#)) }
    private func exit(_ fields: String) -> Step { .message(.text(#"{"t":"exit",\#(fields)}"#)) }

    private func until(_ done: @MainActor () async -> Bool) async throws {
        for _ in 0..<1000 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("timed out")
    }
}

/// Holds every wait until opened, whatever is cancelled meanwhile.
private actor Gate {
    private var opened = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        opened = true
        for waiter in waiting { waiter.resume() }
        waiting.removeAll()
    }
}

/// A scripted message.
enum Step: Sendable {
    case message(TerminalMessage)
}

/// Hands out sockets in turn and remembers each `after`; past the last, refuses (or says the terminal is gone).
private actor Opener {
    private var sockets: [ScriptedSocket]
    private let thenGone: Bool
    private var refuseFirst: (any Error)?
    private(set) var afters: [UInt64] = []

    init(_ sockets: [ScriptedSocket], thenGone: Bool = false, refuseFirst: (any Error)? = nil) {
        self.sockets = sockets
        self.thenGone = thenGone
        self.refuseFirst = refuseFirst
    }

    nonisolated var open: TerminalAttachment.Opener { { after in try await self.next(after) } }

    private func next(_ after: UInt64) throws -> any TerminalSocket {
        afters.append(after)
        if let refusal = refuseFirst {
            refuseFirst = nil
            throw refusal
        }
        guard !sockets.isEmpty else { throw thenGone ? TerminalGone() as any Error : URLError(.cannotConnectToHost) }
        return sockets.removeFirst()
    }
}

/// Delivers its steps, then closes with `closeCode` (or waits until closed).
private actor ScriptedSocket: TerminalSocket {
    private var steps: [Step]
    private let holdOpen: Bool
    private var closed = false
    private let code: Int
    private(set) var sent: [TerminalMessage] = []

    init(_ steps: [Step], holdOpen: Bool = false, closeCode: Int = 1006) {
        self.steps = steps
        self.holdOpen = holdOpen
        code = closeCode
    }

    var closeCode: Int { code }
    var isClosed: Bool { closed }

    /// The link drops from Core's side.
    func drop() { closed = true }

    func send(_ message: TerminalMessage) { sent.append(message) }

    func receive() async throws -> TerminalMessage {
        while true {
            while steps.isEmpty, holdOpen, !closed { try await Task.sleep(for: .milliseconds(2)) }
            guard !steps.isEmpty, !closed else { throw URLError(.networkConnectionLost) }
            if case .message(let message) = steps.removeFirst() { return message }
        }
    }

    nonisolated func close() { Task { await shut() } }
    private func shut() { closed = true }
}
