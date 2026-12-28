import AinkradKit
import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// The bell (flash, mark, toast, notification) and Pause and Resume.
@MainActor
struct TerminalBellAndPauseTests: TerminalFixtures {
    @Test func aBellMarksATerminalYouAreNotLookingAt() {
        let (model, scratch) = railModel()
        _ = scratch
        var notified: [String] = []
        model.notifyBell = { item in notified.append(item.id) }
        model.inFront = { true }
        model.open("a", fromList: false)
        model.rang("a")
        model.rang("b")
        #expect(model.bells["a"] == nil && model.bells["b"] != nil && notified == ["b"])
        model.show("b")
        #expect(model.bells["b"] == nil)
    }

    @Test func theBellFlashesWhatYouSeeAndNotifiesOnlyWhatYouDont() {
        let (model, scratch) = model()
        _ = scratch
        var notified: [String] = []
        model.notifyBell = { item in notified.append(item.id) }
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
        #expect(item.bellWords == "a rang")
        var named = item
        named.lastLine = "✓ 54 tests passed"
        #expect(named.bellWords == "a rang · ✓ 54 tests passed")
    }

    @Test func theBellClearsOnViewAndNeverOutranksEndedOrPaused() {
        let (model, scratch) = model(terminals: [terminal("a", age: 30), terminal("e", age: 10, state: .ended)])
        _ = scratch
        var front = false
        model.inFront = { front }
        model.open("a", fromList: false)
        model.rang("a")
        #expect(model.bells["a"] != nil)
        front = true
        model.cameToFront()
        #expect(model.bells["a"] == nil)
        // An ended terminal is never marked; Ended wins over a bell anyway.
        model.rang("e")
        #expect(model.bells["e"] == nil)
        let ended = model.item("e")!
        #expect(TerminalLook.of(ended, bell: now, now: now).word == "Ended · exit 3")
        #expect(TerminalLook.ended(TerminalExit(reason: "machine_removed")).word == "Ended · machine removed")
        #expect(TerminalLook.ended(TerminalExit(reason: "something_new")).word == "Ended")
    }

    @Test func pausedComesFromTheMachineAndOutranksABell() {
        let (model, scratch) = model()
        _ = scratch
        // Output that only mentions "suspended": no Resume.
        model.stores.terminalLines.apply(.init(id: "a", text: "zsh: suspended  ping example.com"))
        #expect(!model.isPaused("a"))
        // The machine says a job is stopped, with the prompt as the last line (any ⌃Z, not only this app's):
        // Paused, Resume offered, even while a bell shows.
        model.stores.terminalLines.apply(.init(id: "a", text: "╰─ ─╯", paused: true))
        #expect(model.isPaused("a") && model.look(model.item("a")!).word == "Paused")
        model.rang("a")
        #expect(model.look(model.item("a")!).word == "Paused")
        #expect(TerminalMenus.command(model.item("a")!, model: model).contains { $0.title == "Resume" })
        // The next event without it: running again.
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
        model.stores.terminalLines.apply(.init(id: "a", text: "zsh: suspended  ping example.com", paused: true))
        model.signal("a", .resume)
        for _ in 0..<300 where server.received.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(server.received.contains(.binary(Data("\u{1A}".utf8))))
        #expect(server.received.contains(.binary(Data("fg\r".utf8))))
        link.detach()
        server.stop()
    }
}
