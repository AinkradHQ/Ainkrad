import AinkradKit
import AppKit
import Foundation
import Testing

@testable import AinkradMac

/// Terminals: the list's groups and words, the shortcuts, a screen's link rules, and moving around the app.
@MainActor
struct TerminalsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(
        _ id: String, _ machine: String, _ title: String, state: TerminalState = .running, line: String = "",
        age: TimeInterval = 0, folder: TerminalFolder = .home
    ) -> TerminalItem {
        TerminalItem(
            id: id, machineID: machine, title: title, folder: folder, branch: nil, state: state, lastLine: line,
            error: nil, startedAt: now.addingTimeInterval(-age), changedAt: now)
    }

    private let machines = [
        TerminalMachine(id: "m1", name: "studio-mac", online: true, isMac: true),
        TerminalMachine(id: "m2", name: "lab-box", online: true, isMac: false),
        TerminalMachine(id: "m3", name: "build-box", online: false, isMac: false),
    ]

    // MARK: The list

    @Test func terminalsGroupUnderTheirMachinesOldestFirstAndFindMatchesEveryWord() {
        let all = [
            item("a", "m2", "htop", line: "Load average 2.14", age: 10),
            item("b", "m1", "dev server", line: "[vite] hmr update", age: 30),
            item("c", "m1", "harbor-web", age: 60, folder: .project(id: "p", name: "Harbor app", repo: "harbor-web")),
        ]
        let groups = TerminalList.groups(all, machines: machines)
        #expect(groups.map(\.machine.name) == ["studio-mac", "lab-box"])
        #expect(groups[0].terminals.map(\.id) == ["c", "b"])
        #expect(TerminalList.order(groups).map(\.id) == ["c", "b", "a"])
        #expect(TerminalList.groups(all, machines: machines, query: "VITE").flatMap(\.terminals).map(\.id) == ["b"])
        #expect(TerminalList.groups(all, machines: machines, query: "lab-box").flatMap(\.terminals).map(\.id) == ["a"])
        #expect(
            TerminalList.groups(all, machines: machines, query: "harbor app").flatMap(\.terminals).map(\.id) == ["c"])
        #expect(TerminalList.groups(all, machines: machines, query: "nothing").isEmpty)
    }

    @Test func theHeaderCountsTerminalsRunningAndMachinesOnline() {
        #expect(TerminalList.summary([], machines: machines) == "A shell on any of your machines")
        let all = [
            item("a", "m1", "zsh"), item("b", "m2", "x", state: .ended(TerminalExit(reason: "exited", code: 0))),
        ]
        #expect(TerminalList.summary(all, machines: machines) == "2 terminals · 1 running · 2 of 3 machines online")
    }

    @Test func everyStateHasItsWordsAndTone() {
        let t = item("a", "m1", "zsh")
        #expect(TerminalLook.of(t) == TerminalLook(tone: .live, word: "Running"))
        #expect(TerminalLook.of(t, paused: true) == TerminalLook(tone: .amber, word: "Paused"))
        #expect(TerminalLook.of(t, bell: now.addingTimeInterval(-90), now: now).word == "Bell rang · 1 min ago")
        func ended(_ how: TerminalExit) -> TerminalLook { TerminalLook.of(item("a", "m1", "x", state: .ended(how))) }
        #expect(ended(TerminalExit(reason: "exited", code: 0)) == TerminalLook(tone: .quiet, word: "Ended · exit 0"))
        #expect(ended(TerminalExit(reason: "exited", code: 1)) == TerminalLook(tone: .amber, word: "Ended · exit 1"))
        #expect(ended(TerminalExit(reason: "exited", signal: "KILL")).word == "Ended · signal KILL")
        #expect(ended(TerminalExit(reason: "machine_restarted")).word == "Ended · machine restarted")
        #expect(ended(TerminalExit(reason: "failed")) == TerminalLook(tone: .amber, word: "Couldn't start"))
        #expect(ended(TerminalExit(reason: "idle")).word == "Ended · closed after a day unused")
        #expect(ended(TerminalExit(reason: "ended")).word == "Ended from another device")
        #expect(
            TerminalWell.endedLine(
                TerminalExit(reason: "exited", code: 1), machine: nil, error: nil, outputShown: false)
                == "The shell is gone. Restart in the same folder, or close it.")
        #expect(
            TerminalWell.endedLine(TerminalExit(reason: "exited", code: 0), machine: nil, error: nil, outputShown: true)
                == "The output above stays until you close it.")
        #expect(TerminalLook.of(item("a", "m1", "x", state: .machineOffline)).word == "Machine offline")
        #expect(
            TerminalFolder.session(id: "s", title: "Fix the login redirect", repo: nil).label
                == "AI Session: Fix the login redirect")
        #expect(
            TerminalFolder.project(id: "p", name: "Harbor app", repo: "harbor-web").label == "Harbor app / harbor-web")
    }

    // MARK: Shortcuts

    @Test func terminalsHaveTheirKeysAndCommandsReachTheApp() {
        #expect(ShellShortcut.newTerminal.defaultCombo?.display == "⌘T")
        #expect(ShellShortcut.newTerminalAdvanced.defaultCombo?.display == "⌥⌘T")
        #expect(Route.terminals.command.defaultCombo?.display == "⇧⌘T")
        let shell = ShellModel(defaults: Scratch().defaults)
        var asked: [Bool] = []
        shell.newTerminal = { asked.append($0) }
        shell.run(.newTerminal)
        shell.run(.newTerminalAdvanced)
        #expect(asked == [false, true] && shell.route == .terminals)
        #expect(Launcher.entries(shell).contains { $0.target == .command(.newTerminal) })
        #expect(Launcher.entries(shell).contains { $0.target == .route(.terminals) })
    }

    // MARK: A screen's link

    @Test func historyIsDrawnWithoutAnswersAndOnlyLiveOutputIsAnswered() async throws {
        let socket = Socket([
            size(80, 24, mine: true), output(0, "\u{1b}[c"), live(3), output(3, "\u{1b}[c"),
        ])
        let engine = Engine()
        let link = TerminalLink(id: "t", open: { _ in socket }, engine: engine, sleep: { _ in })
        link.layoutWait = .zero
        link.start()
        try await until { engine.fed.count == 2 }
        #expect(engine.fed.map(\.history) == [true, false])
        // The engine answers what live output asks; history's question goes unanswered.
        try await until { await socket.inputs.count == 1 }
        #expect(await socket.inputs == [Data("ANSWER".utf8)])
        link.detach()
    }

    @Test func replayAndLiveBytesReachTheScreenWhileAnotherDeviceSizesIt() async throws {
        let socket = Socket(
            [size(120, 34, mine: false), output(0, "hello\r\n"), live(7), output(7, "$ ")], holdOpen: true)
        let engine = Engine()
        let link = TerminalLink(id: "t", open: { _ in socket }, engine: engine, sleep: { _ in })
        link.layoutWait = .zero
        link.start()
        try await until { engine.fed.count == 2 }
        #expect(engine.fed.map(\.data) == [Data("hello\r\n".utf8), Data("$ ".utf8)])
        #expect(engine.fed.map(\.history) == [true, false])
        #expect(link.state == .attached && engine.mode == .letterbox(cols: 120, rows: 34))
        link.detach()
    }

    @Test func anotherDevicesSizeLetterboxesUntilThisOneTypesOrTakesItBack() async throws {
        let socket = Socket([size(80, 24, mine: false)], holdOpen: true)
        let engine = Engine()
        let link = TerminalLink(id: "t", open: { _ in socket }, engine: engine, sleep: { _ in })
        link.layoutWait = .zero
        link.start()
        try await until { link.letterbox != nil }
        #expect(link.letterbox?.cols == 80 && engine.mode == .letterbox(cols: 80, rows: 24))
        link.send(Data("l".utf8))
        #expect(link.letterbox == nil && engine.mode == .fill)
        try await until { await socket.texts.contains(#"{"t":"claim"}"#) }
        try await until { await socket.inputs == [Data("l".utf8)] }
        link.detach()
    }

    @Test func aResumedAttachSaysNothingWasLostAndAResetDoesNot() async throws {
        let first = Socket([size(80, 24, mine: true), live(0), output(0, "ab")])
        let second = Socket([size(80, 24, mine: true), output(2, "cdef"), live(6), output(6, "g")], holdOpen: true)
        let sockets = Sockets([first, second])
        // Reconnect waits pass at once; the note's 2.6 s doesn't, so it stays to be read.
        let link = TerminalLink(
            id: "t", open: { _ in try await sockets.next() }, engine: Engine(),
            sleep: { if $0 > .seconds(1) { try await Task.sleep(for: .seconds(60)) } })
        link.layoutWait = .zero
        link.start()
        try await until { link.note != nil }
        #expect(link.note == .resumed(bytes: 4))
        // After a reset the ring starts over: the next live output claims nothing.
        link.handle(.attached(resumed: true))
        link.handle(.reset(offset: 100))
        link.handle(.output(Data("x".utf8), history: true))
        link.handle(.output(Data("y".utf8), history: false))
        #expect(link.note == .resumed(bytes: 4))
        link.detach()
    }

    @Test func aSnapshotOfAScreenShowsItsText() throws {
        let surface = TerminalSurface()
        surface.apply(TerminalStyle())
        surface.container.frame = CGRect(x: 0, y: 0, width: 400, height: 160)
        surface.container.layoutSubtreeIfNeeded()
        surface.feed(Data("HELLO WORLD █████\r\n".utf8), history: false)
        let image = surface.container.snapshot()
        let rep = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init))
        let background = TerminalColors.ns(TerminalTheme.graphite.colors.background).usingColorSpace(.sRGB)!
        var ink = 0
        for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(c.brightnessComponent - background.brightnessComponent) > 0.3 { ink += 1 }
            }
        }
        #expect(ink > 50)
    }

    @Test func onlyARealFrameSendsItsSizeAndAFitStormSendsTheLastOne() async throws {
        let socket = Socket([size(80, 24, mine: true), live(0)], holdOpen: true)
        let engine = Engine()
        engine.hasRealFrame = false
        engine.size = (2, 40)
        // Every wait (the settle too) passes at once, a little later.
        let link = TerminalLink(
            id: "t", open: { _ in socket }, engine: engine, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
        link.layoutWait = .milliseconds(30)
        link.start()
        try await until { link.state == .attached && !link.stats.sizing }
        // Past the layout wait with no real frame: history may draw, but no size goes.
        engine.onFit?(2, 40)
        try await Task.sleep(for: .milliseconds(40))
        #expect(await socket.texts.isEmpty && link.sentSizes.isEmpty)
        // A real frame mid-animation: only the size it settles on goes, never a squeezed one.
        engine.hasRealFrame = true
        for (cols, rows) in [(3, 2), (60, 20), (120, 40), (172, 58)] {
            engine.size = (cols, rows)
            engine.onFit?(cols, rows)
        }
        try await until { await !socket.texts.isEmpty }
        try await Task.sleep(for: .milliseconds(40))
        #expect(await socket.texts == [#"{"t":"resize","cols":172,"rows":58}"#])
        #expect(link.sentSizes == ["172x58 fit"])
        // A size under the floor from a real frame still goes nowhere.
        engine.size = (12, 3)
        engine.onFit?(12, 3)
        try await Task.sleep(for: .milliseconds(40))
        #expect(await socket.texts.count == 1)
        link.detach()
    }

    // MARK: Moving around

    private func model() -> (TerminalsModel, Scratch) {
        let scratch = Scratch()
        let stores = CoreStores()
        stores.runners.load(
            machines.map {
                Runner(
                    id: $0.id, name: $0.name, platform: $0.isMac ? "macos-arm64" : "linux-x86_64", online: $0.online,
                    agents: [],
                    version: "1", lastSeenAt: now)
            })
        func t(_ id: String, _ runner: String, _ age: TimeInterval) -> Terminal {
            Terminal(
                id: id, runnerId: runner, folder: .init(kind: .home), title: id, state: .running,
                createdAt: now.addingTimeInterval(-age), updatedAt: now)
        }
        stores.terminals.load([t("a", "m1", 30), t("b", "m1", 20), t("c", "m2", 10)])
        return (TerminalsModel(stores: stores, defaults: scratch.defaults) { nil }, scratch)
    }

    @Test func numbersCycleAndSplitWalkTheRail() {
        let (model, scratch) = model()
        _ = scratch
        // Machines by name: lab-box (c), then studio-mac (a, b).
        #expect(model.order.map(\.id) == ["c", "a", "b"])
        model.jump(2)
        #expect(model.openID == "a" && model.current?.id == "a")
        model.cycle(1)
        #expect(model.openID == "b")
        model.cycle(1)
        #expect(model.openID == "c")
        model.toggleSplit()
        #expect(model.splitID == "a" && model.paneID == "c")
        // ⌘3 replaces the pane that has focus.
        model.paneID = "a"
        model.jump(3)
        #expect(model.openID == "c" && model.splitID == "b" && model.paneID == "b")
        model.closePane("c")
        #expect(model.openID == "b" && model.splitID == nil)
        model.back()
        #expect(model.openID == nil)
    }

    @Test func openingFollowsSettingsAndTheRailChoiceIsKept() {
        let (model, scratch) = model()
        scratch.defaults.set(true, forKey: Prefs.startInFocus.key)
        scratch.defaults.set(true, forKey: Prefs.hideRailOnOpen.key)
        model.open("a")
        #expect(model.focus && model.railHidden)
        model.toggleRail()
        #expect(!model.focus && !model.railHidden && !Prefs.railHidden.read(scratch.defaults))
        model.toggleRail()
        #expect(Prefs.railHidden.read(scratch.defaults))
    }

    @Test func aBellMarksATerminalYouAreNotLookingAt() {
        let (model, scratch) = model()
        _ = scratch
        var notified: [String] = []
        model.notifyBell = { item, _ in notified.append(item.id) }
        model.inFront = { true }
        model.open("a", fromList: false)
        model.rang("a")
        model.rang("b")
        #expect(model.bells["a"] == nil && model.bells["b"] != nil && notified == ["b"])
        model.show("b")
        #expect(model.bells["b"] == nil)
    }

    // MARK: Helpers

    private func output(_ offset: UInt64, _ text: String) -> TerminalMessage {
        .binary(Data((0..<8).reversed().map { UInt8(truncatingIfNeeded: offset >> ($0 * 8)) }) + Data(text.utf8))
    }
    private func size(_ cols: Int, _ rows: Int, mine: Bool) -> TerminalMessage {
        .text(#"{"t":"size","cols":\#(cols),"rows":\#(rows),"mine":\#(mine)}"#)
    }
    private func live(_ offset: UInt64) -> TerminalMessage { .text(#"{"t":"live","offset":\#(offset)}"#) }

    private func until(_ done: @MainActor () async -> Bool) async throws {
        for _ in 0..<1000 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("timed out")
    }
}

/// An engine that records what it draws and, like a real emulator, answers a query in what it draws.
@MainActor
private final class Engine: TerminalEngine {
    let view = NSView()
    var onInput: ((Data, Bool) -> Void)?
    var onFit: ((Int, Int) -> Void)?
    var onBell: (() -> Void)?
    var onEnd: (() -> Void)?
    var isLaidOut: Bool { true }
    var hasRealFrame = true
    var size: (cols: Int, rows: Int) = (100, 30)
    var isFocused: Bool { false }
    var fullScreenProgram: Bool { false }
    private(set) var fed: [(data: Data, history: Bool)] = []
    private(set) var mode = TerminalLayoutMode.fill

    func apply(_ style: TerminalStyle) {}
    func feed(_ data: Data, history: Bool) {
        fed.append((data, history))
        // A real surface drops the answer while it draws history (`TerminalSurface.replaying`).
        if !history, data == Data("\u{1b}[c".utf8) { onInput?(Data("ANSWER".utf8), false) }
    }
    func reset() {}
    func layoutMode(_ mode: TerminalLayoutMode) { self.mode = mode }
    func layoutNow() {}
    func focus() {}
}

private actor Sockets {
    private var sockets: [Socket]
    init(_ sockets: [Socket]) { self.sockets = sockets }
    func next() throws -> any TerminalSocket {
        guard !sockets.isEmpty else { throw URLError(.cannotConnectToHost) }
        return sockets.removeFirst()
    }
}

/// Delivers its messages, then closes (or waits until closed); keeps what the app sent.
private actor Socket: TerminalSocket {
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
