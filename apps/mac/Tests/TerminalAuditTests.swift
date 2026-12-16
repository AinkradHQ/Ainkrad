import AinkradKit
import AppKit
import Foundation
import Testing

@testable import AinkradMac

/// The fixes from the Terminals end-to-end audit (Docs/Audits/2026-12-15-terminals-e2e-audit.md), by T-id.
@MainActor
struct TerminalAuditTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func model(
        core: CoreConnection? = nil, terminals: [Terminal]? = nil
    ) -> (TerminalsModel, Scratch) {
        let scratch = Scratch()
        let stores = CoreStores()
        stores.runners.load([
            Runner(
                id: "m1", name: "lab-box", platform: "linux-x86_64", online: true, agents: [], version: "1",
                lastSeenAt: now)
        ])
        stores.terminals.load(
            terminals ?? [
                terminal("a", age: 30), terminal("b", age: 20),
            ])
        return (TerminalsModel(stores: stores, defaults: scratch.defaults) { core }, scratch)
    }

    private func terminal(
        _ id: String, age: TimeInterval, state: Terminal.StatePayload = .running,
        folder: Components.Schemas.TerminalFolder = .init(kind: .home), line: String? = nil
    ) -> Terminal {
        Terminal(
            id: id, runnerId: "m1", folder: folder, title: id, state: state, lastLine: line,
            reason: state == .ended ? .exited : nil, exitCode: state == .ended ? 0 : nil,
            createdAt: now.addingTimeInterval(-age), updatedAt: now)
    }

    // MARK: T-3, T-35, T-37: Pause and Resume, read from the screen

    @Test func pausedOnlyAfterThisAppSentControlZAndTheShellSaidSo() {
        #expect(TerminalLook.isJobStopped("zsh: suspended  ping example.com"))
        #expect(TerminalLook.isJobStopped("[1]+  Stopped                 ping example.com"))
        #expect(!TerminalLook.isJobStopped("Your account suspended until Monday"))
        let (model, scratch) = model()
        _ = scratch
        // Output that only mentions "suspended": no Resume.
        model.stores.terminalLines.apply(.init(id: "a", text: "Your account suspended until Monday"))
        #expect(!model.isPaused("a"))
        // ⌃Z from here, then the shell's line: Paused, Resume offered, even while a bell shows.
        model.pauses["a"] = .sent
        model.stores.terminalLines.apply(.init(id: "a", text: "zsh: suspended  ping example.com"))
        #expect(model.isPaused("a") && model.look(model.item("a")!).word == "Paused")
        model.rang("a")
        #expect(model.look(model.item("a")!).word == "Paused")
        #expect(TerminalMenus.command(model.item("a")!, model: model).contains { $0.title == "Resume" })
        // The next other line: running again.
        model.stores.terminalLines.apply(.init(id: "a", text: "64 bytes from 93.184.216.34"))
        #expect(!model.isPaused("a"))
        #expect(TerminalMenus.command(model.item("a")!, model: model).contains { $0.title == "Pause" })
    }

    @Test func pauseTypesControlZAndResumeTypesFg() async throws {
        let server = try FrameServer(frames: [
            .text(#"{"t":"size","cols":120,"rows":34,"mine":true}"#), .text(#"{"t":"live","offset":0}"#),
        ])
        let port = try await server.start()
        let core = CoreConnection(endpoint: try CoreEndpoint("http://127.0.0.1:\(port)"), token: "test")
        let (model, scratch) = model(core: core)
        _ = scratch
        let link = try #require(model.link("a"))
        for _ in 0..<300 where link.state != .attached { try await Task.sleep(for: .milliseconds(10)) }
        model.signal("a", .pause)
        model.stores.terminalLines.apply(.init(id: "a", text: "zsh: suspended  ping example.com"))
        model.signal("a", .resume)
        for _ in 0..<300 where server.received.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(server.received.contains(.binary(Data("\u{1A}".utf8))))
        #expect(server.received.contains(.binary(Data("fg\r".utf8))))
        link.detach()
        server.stop()
    }

    // MARK: T-6: Resumed on reopen and after a restart

    @Test func aScreenThatResumesFromAKeptOffsetSaysNothingWasLost() {
        let link = TerminalLink(id: "t", open: { _ in throw URLError(.cancelled) }, engine: Engine(), knownOffset: 15)
        link.handle(.attached(resumed: false))
        link.handle(.output(Data(repeating: 65, count: 20), history: true))
        link.handle(.live(offset: 20))
        #expect(link.note == .resumed(bytes: 5))

        // The ring no longer holds where it stood: nothing claims "nothing was lost".
        let lost = TerminalLink(id: "u", open: { _ in throw URLError(.cancelled) }, engine: Engine(), knownOffset: 15)
        lost.handle(.attached(resumed: false))
        lost.handle(.reset(offset: 30))
        lost.handle(.live(offset: 40))
        #expect(lost.note == nil)

        // A first screen with nothing kept says nothing either.
        let first = TerminalLink(id: "v", open: { _ in throw URLError(.cancelled) }, engine: Engine())
        first.handle(.attached(resumed: false))
        first.handle(.live(offset: 40))
        #expect(first.note == nil)
    }

    @Test func theOffsetIsKeptPerTerminalAcrossLaunches() {
        let (model, scratch) = model()
        model.keep(offset: 4096, for: "a")
        let again = TerminalsModel(stores: CoreStores(), defaults: scratch.defaults) { nil }
        #expect(again.offset("a") == 4096 && again.offset("b") == nil)
        model.heard(
            try! Event(
                json: Data(
                    #"{"seq":1,"at":"2026-12-15T10:00:00Z","kind":"terminal.deleted","subject":"a","data":{"id":"a"}}"#
                        .utf8)))
        #expect(model.offset("a") == nil)
    }

    // MARK: T-7: the AI Session tab after exit

    @Test func theSessionTabKeepsAnEndedTerminal() {
        let session = Components.Schemas.TerminalFolder(kind: .session, id: "s1")
        let (model, scratch) = model(terminals: [terminal("old", age: 60, state: .ended, folder: session)])
        _ = scratch
        let s = Session(
            id: "s1", projectId: "p1", runnerId: "m1", agent: "claude", title: "Fix it", state: .waiting, branch: "b",
            branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil,
            archived: false, createdAt: now, updatedAt: now)
        #expect(model.sessionTerminal(s)?.id == "old")
        #expect(model.sessionTerminal(s)?.state.isEnded == true)
    }

    // MARK: T-9: answers aren't typing

    @Test func onlyTheSizingScreenAnswersAndAnAnswerNeverTakesTheSize() async throws {
        let socket = AuditSocket([.text(#"{"t":"size","cols":80,"rows":24,"mine":false}"#)])
        let engine = Engine()
        let link = TerminalLink(id: "t", open: { _ in socket }, engine: engine, sleep: { _ in })
        link.layoutWait = .zero
        link.start()
        for _ in 0..<300 where link.letterbox == nil { try await Task.sleep(for: .milliseconds(5)) }
        // An answer while another device sizes: dropped. Then typing: the size comes back, and bytes go in order,
        // so had the answer gone it would come first.
        engine.onInput?(Data("\u{1b}[?1;2c".utf8), false)
        engine.onInput?(Data("l".utf8), true)
        try await until { await socket.sent.contains(.binary(Data("l".utf8))) }
        let typed = await socket.sent.filter { if case .binary = $0 { true } else { false } }
        #expect(link.letterbox == nil && typed == [.binary(Data("l".utf8))])
        // Now this screen sizes, and its answers go.
        engine.onInput?(Data("\u{1b}[?1;2c".utf8), false)
        try await until { await socket.sent.contains(.binary(Data("\u{1b}[?1;2c".utf8))) }
        #expect(await socket.sent.contains(.text(#"{"t":"claim"}"#)))
        link.detach()
    }

    // MARK: T-2, T-8: the shell's title, the folder's path

    @Test func theShellsTitleShowsOverTheLabelAndThePathIsCopied() {
        var withPath = terminal("a", age: 30)
        withPath.path = "/home/dev/harbor-web"
        let (model, scratch) = model(terminals: [withPath, terminal("b", age: 20)])
        _ = scratch
        model.stores.terminalLines.apply(.init(id: "a", text: "ok", title: "vim notes.md"))
        #expect(model.item("a")?.title == "vim notes.md" && model.item("b")?.title == "b")
        model.stores.terminalLines.apply(.init(id: "a", text: "ok", title: nil))
        #expect(model.item("a")?.title == "a")
        func copies(_ id: String) -> Bool {
            TerminalMenus.more(model.item(id)!, model: model).contains { $0.title == "Copy Folder Path" }
        }
        #expect(copies("a") && !copies("b"))
        #expect(
            TerminalWell.endedLine(
                TerminalExit(reason: "failed", error: "No such folder: ~/gone"), machine: nil,
                error: "No such folder: ~/gone", outputShown: false) == "No such folder: ~/gone")
    }

    // MARK: T-10: the idle warning

    @Test func anIdleTerminalSaysWhenItCloses() {
        #expect(TerminalIdle.words(now.addingTimeInterval(3600), now: now) == "Closes in 1 h unless you use it")
        #expect(TerminalIdle.words(now.addingTimeInterval(720), now: now) == "Closes in 12 min unless you use it")
        #expect(TerminalIdle.words(now, now: now) == "Closes in 1 min unless you use it")
    }

    // MARK: T-12, T-13, T-14, T-18: the bell

    @Test func theBellFlashesWhatYouSeeAndNotifiesOnlyWhatYouDont() {
        let (model, scratch) = model()
        _ = scratch
        var notified: [String] = []
        model.notifyBell = { item, _ in notified.append(item.id) }
        model.inFront = { true }
        model.open("a", fromList: false)
        model.rang("a")
        #expect(model.flashes["a"] != nil && model.bells["a"] == nil && notified.isEmpty)
        // A terminal in the AI Session panel you're looking at: a flash, no banner.
        model.panelInFront = { _ in true }
        model.rang("b", in: .panel)
        #expect(model.bells["b"] == nil && notified.isEmpty)
        // In Focus: the quiet toast only.
        model.setFocus(true)
        model.rang("b")
        #expect(model.focusToast?.id == "b" && notified.isEmpty)
        model.setFocus(false)
        model.rang("b")
        #expect(notified == ["b"])
        let item = model.item("a")!
        #expect(SessionAlerts.bellWords(item) == "a rang")
        var named = item
        named.lastLine = "✓ 54 tests passed"
        #expect(SessionAlerts.bellWords(named) == "a rang · ✓ 54 tests passed")
    }

    // MARK: T-17: no split at 640

    @Test func aNarrowWindowHasNoSplit() {
        let (model, scratch) = model()
        _ = scratch
        model.open("a", fromList: false)
        model.toggleSplit()
        #expect(model.splitID == "b")
        model.narrow = true
        #expect(model.splitID == nil)
        model.toggleSplit()
        #expect(
            model.splitID == nil
                && !TerminalMenus.more(model.item("a")!, model: model).contains { $0.title == "Split in Two" })
    }

    // MARK: T-19: no clipboard from replay

    @Test func replayedHistoryNeverWritesTheClipboard() {
        let board = NSPasteboard.general
        let kept = board.string(forType: .string)
        defer {
            board.clearContents()
            if let kept { board.setString(kept, forType: .string) }
        }
        board.clearContents()
        board.setString("before", forType: .string)
        let surface = TerminalSurface()
        surface.apply(TerminalStyle())
        // OSC 52, "c" clipboard, base64 of "replayed".
        surface.feed(Data("\u{1b}]52;c;cmVwbGF5ZWQ=\u{07}".utf8), history: true)
        #expect(board.string(forType: .string) == "before")
        surface.feed(Data("\u{1b}]52;c;bGl2ZQ==\u{07}".utf8), history: false)
        #expect(board.string(forType: .string) == "live")
    }

    // MARK: T-20, T-34, T-35: failures leave things as they were, and say so

    @Test func withoutCoreNothingIsRemovedAndATostSaysWhy() {
        let (model, scratch) = model(terminals: [terminal("old", age: 60, state: .ended)])
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        model.restart("old")
        model.end("old")
        model.quickOpen()
        #expect(model.item("old") != nil)
        #expect(toasts.allSatisfy { $0.hasPrefix("Not connected to Core") } && toasts.count == 3)
        // "Last used" waits for a terminal that opened.
        #expect(Prefs.terminalMachine.read(scratch.defaults) == "")
    }

    // MARK: T-21, T-22: reconnecting

    @Test func aRefusalWhileTheMachineIsOnlineReadsAsReconnecting() {
        let link = TerminalLink(id: "t", open: { _ in throw URLError(.cancelled) }, engine: Engine())
        link.handle(.reconnecting(wait: .zero, machineOffline: true))
        let item = TerminalItem(
            id: "t", machineID: "m1", title: "t", folder: .home, branch: nil, state: .running, lastLine: "",
            error: nil, startedAt: now, changedAt: now)
        #expect(Cover(item: item, link: link, machineOnline: true) == .reconnecting)
        #expect(Cover(item: item, link: link, machineOnline: false) == .offline)
    }

    @Test func everyAttachSendsTheSizeAgain() async throws {
        let first = AuditSocket([.text(#"{"t":"size","cols":80,"rows":24,"mine":true}"#)], holdOpen: false)
        let second = AuditSocket([.text(#"{"t":"size","cols":80,"rows":24,"mine":true}"#)], holdOpen: true)
        let sockets = AuditSockets([first, second])
        let link = TerminalLink(id: "t", open: { _ in try await sockets.next() }, engine: Engine(), sleep: { _ in })
        link.layoutWait = .zero
        link.start()
        for _ in 0..<300 where link.sentSizes.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(link.sentSizes == ["100x30 attach", "100x30 attach"])
        link.detach()
    }

    // MARK: T-18: ⌘⌫ only outside text

    @Test func commandDeleteEndsNothingWhileATextFieldHasTheKeys() {
        let (model, scratch) = model()
        _ = scratch
        model.selection = "b"
        #expect(model.endTarget(firstResponder: nil) == "b")
        #expect(model.endTarget(firstResponder: NSTextView()) == nil)
        model.open("a", fromList: false)
        #expect(model.endTarget(firstResponder: NSView()) == "a")
        model.renaming = "a"
        #expect(model.endTarget(firstResponder: NSView()) == nil)
    }

    // MARK: Ended terminals leave the list (Ahmed, 2026-12-16)

    @Test func endedTerminalsLeaveTheListsUnlessOnScreen() {
        let (model, scratch) = model(terminals: [
            terminal("a", age: 30), terminal("b", age: 20), terminal("e", age: 10, state: .ended),
        ])
        _ = scratch
        #expect(model.order.map(\.id) == ["a", "b"] && model.groups.first?.terminals.count == 2)
        #expect(
            TerminalList.summary(model.listed, machines: model.machines)
                == "2 terminals · 2 running · 1 of 1 machines online")
        model.query = "e"
        #expect(!model.groups.flatMap(\.terminals).contains { $0.id == "e" })
        model.query = ""
        // Open, it stays (with its Ended card) and has its place in the rail; switched away, it's gone.
        model.open("e", fromList: false)
        #expect(model.order.contains { $0.id == "e" })
        model.show("a")
        #expect(model.order.map(\.id) == ["a", "b"])
        // Only ended ones left: the list is empty.
        let (ended, scratch2) = self.model(terminals: [terminal("x", age: 10, state: .ended)])
        _ = scratch2
        #expect(ended.listed.isEmpty && ended.groups.isEmpty)
    }

    // MARK: ⌘W in Terminals

    @Test func commandWDetachesOnlyWhileATerminalIsOpenInTerminals() {
        let shell = ShellModel(defaults: Scratch().defaults)
        let (model, scratch) = model()
        _ = scratch
        var detached = 0
        shell.detachTerminal = {
            guard model.openID != nil else { return false }
            detached += 1
            model.detach()
            return true
        }
        // A terminal open in Terminals: ⌘W detaches it; the window stays.
        shell.go(.terminals)
        model.open("a", fromList: false)
        shell.run(.closeWindow)
        #expect(detached == 1 && model.openID == nil && shell.strip.openApps.contains(.terminals))
        // The list in Terminals: ⌘W closes the window, as everywhere.
        shell.run(.closeWindow)
        #expect(detached == 1 && !shell.strip.openApps.contains(.terminals))
        // Another app in front, a terminal open behind it: ⌘W is that app's.
        shell.go(.terminals)
        model.open("a", fromList: false)
        shell.go(.projects)
        shell.run(.closeWindow)
        #expect(detached == 1 && model.openID == "a" && !shell.strip.openApps.contains(.projects))
        // Settings over Terminals: ⌘W closes Settings first.
        shell.go(.terminals)
        shell.settingsOpen = true
        shell.run(.closeWindow)
        #expect(detached == 1 && !shell.settingsOpen && model.openID == "a")
    }

    // MARK: T-38, T-44, T-47: words and the probe

    @Test func wordsFollowTheShortcutsAndTheProbeKeepsNoScreenText() {
        #expect(TerminalList.either(["studio-mac", "lab-box", "build-box"]) == "studio-mac, lab-box or build-box")
        #expect(Keys.of(.newTerminal) == " (\(ShellShortcut.newTerminal.keys))")
        #if DEBUG
        let surface = TerminalSurface()
        surface.feed(Data("secret".utf8), history: false)
        #expect(surface.probe["textTail"] == nil && surface.probe["textLength"] as? Int == 6)
        #endif
    }

    private func until(_ done: @MainActor () async -> Bool) async throws {
        for _ in 0..<1000 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("timed out")
    }
}

/// A screen that records nothing and answers nothing.
@MainActor
private final class Engine: TerminalEngine {
    let view = NSView()
    var onInput: ((Data, Bool) -> Void)?
    var onFit: ((Int, Int) -> Void)?
    var onBell: (() -> Void)?
    var onEnd: (() -> Void)?
    var isLaidOut: Bool { true }
    var hasRealFrame: Bool { true }
    var size: (cols: Int, rows: Int) { (100, 30) }
    var isFocused: Bool { false }
    var fullScreenProgram: Bool { false }
    func apply(_ style: TerminalStyle) {}
    func feed(_ data: Data, history: Bool) {}
    func reset() {}
    func layoutMode(_ mode: TerminalLayoutMode) {}
    func layoutNow() {}
    func focus() {}
}

private actor AuditSockets {
    private var sockets: [AuditSocket]
    init(_ sockets: [AuditSocket]) { self.sockets = sockets }
    func next() throws -> any TerminalSocket {
        guard !sockets.isEmpty else { throw URLError(.cannotConnectToHost) }
        return sockets.removeFirst()
    }
}

private actor AuditSocket: TerminalSocket {
    private var inbound: [TerminalMessage]
    private let holdOpen: Bool
    private var closed = false
    private(set) var sent: [TerminalMessage] = []

    init(_ inbound: [TerminalMessage], holdOpen: Bool = true) {
        self.inbound = inbound
        self.holdOpen = holdOpen
    }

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
