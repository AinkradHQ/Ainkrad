import AinkradKit
import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// A screen's link: history before live output, answers, sizes and the letterbox, resuming, resting out of view.
@MainActor
struct TerminalLinkTests: TerminalFixtures {
    @Test func historyIsDrawnWithoutAnswersAndOnlyLiveOutputIsAnswered() async throws {
        let socket = ScriptedSocket([
            size(80, 24, mine: true), output(0, "\u{1b}[c"), live(3), output(3, "\u{1b}[c"),
        ])
        let engine = FakeEngine()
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
        let socket = ScriptedSocket(
            [size(120, 34, mine: false), output(0, "hello\r\n"), live(7), output(7, "$ ")], holdOpen: true)
        let engine = FakeEngine()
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
        let socket = ScriptedSocket([size(80, 24, mine: false)], holdOpen: true)
        let engine = FakeEngine()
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
        let first = ScriptedSocket([size(80, 24, mine: true), live(0), output(0, "ab")])
        let second = ScriptedSocket(
            [size(80, 24, mine: true), output(2, "cdef"), live(6), output(6, "g")], holdOpen: true)
        let sockets = ScriptedSockets([first, second])
        // Reconnect waits pass at once; the note's 2.6 s doesn't, so it stays to be read.
        let link = TerminalLink(
            id: "t", open: { _ in try await sockets.next() }, engine: FakeEngine(),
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

    @Test func comingBackFromRestSaysNothingWasResumed() async throws {
        let first = ScriptedSocket([size(80, 24, mine: true), live(0), output(0, "ab")], holdOpen: true)
        let second = ScriptedSocket([size(80, 24, mine: true), live(2), output(2, "c")], holdOpen: true)
        let sockets = ScriptedSockets([first, second])
        let engine = FakeEngine()
        let link = TerminalLink(
            id: "t", open: { _ in try await sockets.next() }, engine: engine,
            sleep: { if $0 > .seconds(1) { try await Task.sleep(for: .seconds(60)) } })
        link.layoutWait = .zero
        link.start()
        try await until { engine.fed.count == 1 }
        link.rest()
        link.wake()
        try await until { engine.fed.count == 2 }
        #expect(link.note == nil)
        link.detach()
    }

    /// Bytes typed for the person (Install on Host…) wait for the link: sent once, after the screen's size; once it
    /// is up, they go at once.
    @Test func bytesSentBeforeAttachGoOnceAfterTheSize() async throws {
        let socket = ScriptedSocket([size(80, 24, mine: true), live(0)], holdOpen: true)
        let engine = FakeEngine()
        engine.hasRealFrame = true
        engine.size = (100, 30)
        let link = TerminalLink(id: "t", open: { _ in socket }, engine: engine, sleep: { _ in })
        link.layoutWait = .zero
        link.sendOnAttach(Data("ssh-copy-id\r".utf8))
        link.start()
        try await until { await socket.inputs.count == 1 }
        let order = await socket.sent.map { message -> String in
            switch message {
            case .text(let text): text.contains("resize") ? "size" : "text"
            case .binary(let data): String(decoding: data, as: UTF8.self)
            }
        }
        #expect(order.filter { $0 != "text" } == ["size", "ssh-copy-id\r"])
        link.sendOnAttach(Data("ls\r".utf8))
        try await until { await socket.inputs.count == 2 }
        #expect(await socket.inputs == [Data("ssh-copy-id\r".utf8), Data("ls\r".utf8)])
        link.detach()
    }

    @Test func onlyARealFrameSendsItsSizeAndAFitStormSendsTheLastOne() async throws {
        let socket = ScriptedSocket([size(80, 24, mine: true), live(0)], holdOpen: true)
        let engine = FakeEngine()
        engine.hasRealFrame = false
        engine.size = (2, 40)
        // Every wait passes at once; each step waits on the settle having run, never on a clock.
        let link = TerminalLink(id: "t", open: { _ in socket }, engine: engine, sleep: { _ in })
        link.layoutWait = .zero
        link.start()
        try await until { link.state == .attached && !link.stats.sizing }
        // No real frame: history may draw, but no size goes.
        engine.onFit?(2, 40)
        try await until { link.settles == 1 }
        #expect(link.sentSizes.isEmpty)
        // A real frame mid-animation: only the size it settles on goes, never a squeezed one.
        engine.hasRealFrame = true
        for (cols, rows) in [(3, 2), (60, 20), (120, 40), (172, 58)] {
            engine.size = (cols, rows)
            engine.onFit?(cols, rows)
        }
        try await until { link.settles == 2 }
        #expect(link.sentSizes == ["172x58 fit"])
        try await until { await socket.texts.count == 1 }
        #expect(await socket.texts == [#"{"t":"resize","cols":172,"rows":58}"#])
        // A size under the floor from a real frame still goes nowhere.
        engine.size = (12, 3)
        engine.onFit?(12, 3)
        try await until { link.settles == 3 }
        #expect(link.sentSizes == ["172x58 fit"])
        link.detach()
    }

    @Test func aWellStillSettlingSendsItsSizeOnce() async throws {
        let engine = FakeEngine()
        let link = TerminalLink(id: "t", open: { _ in throw URLError(.cancelled) }, engine: engine)
        // The pane is still animating in: a fit is waiting to settle when the attach comes.
        engine.onFit?(56, 37)
        link.handle(.attached(resumed: false))
        try await until { link.settles == 1 }
        #expect(link.sentSizes == ["100x30 fit"])
    }

    @Test func everyAttachSendsTheSizeAgain() async throws {
        let first = ScriptedSocket([.text(#"{"t":"size","cols":80,"rows":24,"mine":true}"#)], holdOpen: false)
        let second = ScriptedSocket([.text(#"{"t":"size","cols":80,"rows":24,"mine":true}"#)], holdOpen: true)
        let sockets = ScriptedSockets([first, second])
        let link = TerminalLink(id: "t", open: { _ in try await sockets.next() }, engine: FakeEngine(), sleep: { _ in })
        link.layoutWait = .zero
        link.start()
        for _ in 0..<300 where link.sentSizes.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(link.sentSizes == ["100x30 attach", "100x30 attach"])
        link.detach()
    }

    @Test func onlyTheSizingScreenAnswersAndAnAnswerNeverTakesTheSize() async throws {
        let socket = ScriptedSocket([.text(#"{"t":"size","cols":80,"rows":24,"mine":false}"#)], holdOpen: true)
        let engine = FakeEngine()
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

    @Test func aScreenThatResumesFromAKeptOffsetSaysNothingWasLost() {
        let link = TerminalLink(
            id: "t", open: { _ in throw URLError(.cancelled) }, engine: FakeEngine(), knownOffset: 15)
        link.handle(.attached(resumed: false))
        link.handle(.output(Data(repeating: 65, count: 20), history: true))
        link.handle(.live(offset: 20))
        #expect(link.note == .resumed(bytes: 5))

        // The ring no longer holds where it stood: nothing claims "nothing was lost".
        let lost = TerminalLink(
            id: "u", open: { _ in throw URLError(.cancelled) }, engine: FakeEngine(), knownOffset: 15)
        lost.handle(.attached(resumed: false))
        lost.handle(.reset(offset: 30))
        lost.handle(.live(offset: 40))
        #expect(lost.note == nil)

        // A first screen with nothing kept says nothing either.
        let first = TerminalLink(id: "v", open: { _ in throw URLError(.cancelled) }, engine: FakeEngine())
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

    @Test func aRefusalWhileTheMachineIsOnlineReadsAsReconnecting() {
        let link = TerminalLink(id: "t", open: { _ in throw URLError(.cancelled) }, engine: FakeEngine())
        link.handle(.reconnecting(wait: .zero, machineOffline: true))
        let item = TerminalItem(
            id: "t", machineID: "m1", title: "t", folder: .home, branch: nil, state: .running, error: nil,
            startedAt: now)
        #expect(Cover(item: item, link: link, machineOnline: true) == .reconnecting)
        #expect(Cover(item: item, link: link, machineOnline: false) == .offline)
    }

    @Test func typingWhileTheLinkIsDownSaysItWasNotSent() {
        let link = TerminalLink(id: "t", open: { _ in throw URLError(.cancelled) }, engine: FakeEngine())
        var said = 0
        link.onUnsent = { said += 1 }
        link.handle(.reconnecting(wait: .zero, machineOffline: false))
        link.send(Data("ls\r".utf8))
        link.send(Data("ls\r".utf8))
        #expect(said == 1)
    }

    @Test func anEndedTerminalFillsItsWellAgain() {
        let engine = FakeEngine()
        let link = TerminalLink(id: "t", open: { _ in throw URLError(.cancelled) }, engine: engine)
        link.handle(.size(cols: 120, rows: 34, mine: false))
        #expect(link.letterbox != nil)
        link.handle(.exited(TerminalExit(reason: "exited", code: 3)))
        #expect(link.letterbox == nil && engine.modes.last == .fill)
    }

    @Test func screensOutOfViewRestAndComeBack() {
        let (model, scratch) = model(core: deadCore)
        _ = scratch
        model.open("a", fromList: false)
        let a = try! #require(model.link("a"))
        model.show("b")
        let b = try! #require(model.link("b"))
        #expect(a.resting && !b.resting)
        model.back()
        #expect(b.resting)
        model.open("a", fromList: false)
        #expect(!a.resting && model.link(cached: "a") === a)
        a.detach()
        b.detach()
    }
}
