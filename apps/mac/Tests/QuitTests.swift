import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// Quitting: instant with nothing to ask and nothing waiting; "Quit Ainkrad?" first when asked for; then only the work
/// that can't wait, never longer than the limit; the page asked only while it holds typing.
@MainActor
struct QuitTests {
    private func coordinator(confirm: Bool, canAsk: Bool = true) -> (QuitCoordinator, Replies) {
        let quit = QuitCoordinator()
        let replies = Replies()
        quit.defaults = Scratch().defaults
        quit.defaults.set(confirm, forKey: Prefs.confirmQuit.key)
        quit.canAsk = { canAsk }
        quit.reply = { replies.got.append($0) }
        return (quit, replies)
    }

    final class Replies { var got: [Bool] = [] }

    @Test func nothingToAskOrWaitForQuitsAtOnce() {
        let (quit, replies) = coordinator(confirm: false)
        #expect(quit.shouldTerminate() == .terminateNow)
        #expect(replies.got.isEmpty && !quit.asking)
        // No window to ask in (hidden, logging out): the same.
        let (hidden, _) = coordinator(confirm: true, canAsk: false)
        #expect(hidden.shouldTerminate() == .terminateNow)
    }

    @Test func askingWaitsForTheAnswer() {
        let (quit, replies) = coordinator(confirm: true)
        #expect(quit.shouldTerminate() == .terminateLater)
        #expect(quit.asking && replies.got.isEmpty)
        quit.cancel()
        #expect(replies.got == [false] && !quit.asking)
        #expect(Prefs.confirmQuit.read(quit.defaults), "Cancel keeps asking next time")
    }

    @Test func dontAskAgainTurnsTheQuestionOff() {
        let (quit, replies) = coordinator(confirm: true)
        _ = quit.shouldTerminate()
        quit.dontAskAgain = true
        quit.quit()
        #expect(replies.got == [true])
        #expect(!Prefs.confirmQuit.read(quit.defaults))
        #expect(quit.shouldTerminate() == .terminateNow)
    }

    @Test func keysAnswerWhereverTheKeyboardIs() {
        let (quit, replies) = coordinator(confirm: true)
        #expect(!quit.answer(keyCode: QuitCoordinator.returnKey, characters: "\r", command: false), "not asking")
        _ = quit.shouldTerminate()
        #expect(!quit.answer(keyCode: 0, characters: "a", command: false), "other keys go on")
        #expect(!quit.answer(keyCode: 48, characters: "\t", command: false), "Tab reaches the box")
        #expect(!quit.answer(keyCode: 53, characters: "\u{1b}", command: false), "Esc is CoreEscape's")
        // Esc in any window reaches the question's closer on the one Esc owner.
        #expect(CoreEscape.shared.handle(in: 4242))
        #expect(replies.got == [false] && !quit.asking)
        #expect(!CoreEscape.shared.handle(in: 4242), "its closer went with the question")
        _ = quit.shouldTerminate()
        #expect(quit.answer(keyCode: QuitCoordinator.returnKey, characters: "\r", command: false))
        _ = quit.shouldTerminate()
        #expect(quit.answer(keyCode: QuitCoordinator.enterKey, characters: "\u{3}", command: false))
        _ = quit.shouldTerminate()
        #expect(quit.answer(keyCode: QuitCoordinator.qKey, characters: "q", command: true), "⌘Q again quits")
        #expect(replies.got == [false, true, true, true])
    }

    /// SIGTERM (a relaunch) quits without asking, still waiting for what can't wait.
    @Test func aTerminateSignalSkipsTheQuestion() {
        let (quit, replies) = coordinator(confirm: true)
        quit.skipAsking = true
        #expect(quit.shouldTerminate() == .terminateNow)
        #expect(!quit.asking && replies.got.isEmpty)
    }

    @Test func aSecondQuitWhileAskingQuitsOnTheNextTurn() async {
        let (quit, replies) = coordinator(confirm: true)
        _ = quit.shouldTerminate()
        // AppKit waits for the first quit's reply: the second is cancelled, and never answered inside its own call.
        #expect(quit.shouldTerminate() == .terminateCancel)
        #expect(replies.got.isEmpty)
        #expect(await until { !replies.got.isEmpty })
        #expect(replies.got == [true] && !quit.asking)
    }

    @Test func aQuitWhileWaitingForWorkIsCancelledNotOwedTwice() async {
        let (quit, replies) = coordinator(confirm: false)
        quit.limit = 0.1
        quit.pendingWork = { { try? await Task.sleep(for: .seconds(30)) } }
        #expect(quit.shouldTerminate() == .terminateLater)
        #expect(quit.shouldTerminate() == .terminateCancel)
        #expect(quit.shouldTerminate() == .terminateCancel)
        #expect(await until { !replies.got.isEmpty })
        #expect(replies.got == [true], "one reply, for the one quit AppKit waits on")
    }

    @Test func commandQQuitsInEveryInputSource() {
        let (quit, replies) = coordinator(confirm: true)
        _ = quit.shouldTerminate()
        // AZERTY: the Q key's place types A, and ⌘A is not Quit.
        #expect(!quit.answer(keyCode: QuitCoordinator.qKey, characters: "a", command: true), "AZERTY ⌘A")
        #expect(quit.answer(keyCode: QuitCoordinator.qKey, characters: "ض", command: true), "Arabic")
        #expect(replies.got == [true])
    }

    @Test func confirmedThenWaitsForPendingWorkOnly() async {
        let (quit, replies) = coordinator(confirm: true)
        var finished = false
        quit.pendingWork = {
            {
                try? await Task.sleep(for: .milliseconds(50))
                finished = true
            }
        }
        _ = quit.shouldTerminate()
        quit.quit()
        #expect(replies.got.isEmpty, "the work goes first")
        #expect(await until { !replies.got.isEmpty })
        #expect(finished && replies.got == [true])
    }

    @Test func workThatNeverEndsHoldsTheQuitOnlyUntilTheLimit() async {
        let (quit, replies) = coordinator(confirm: false)
        quit.limit = 0.1
        quit.pendingWork = { { try? await Task.sleep(for: .seconds(30)) } }
        let start = ContinuousClock.now
        #expect(quit.shouldTerminate() == .terminateLater)
        #expect(await until { !replies.got.isEmpty })
        #expect(replies.got == [true])
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(quit.shouldTerminate() == .terminateLater, "answered: a new quit waits for its work again")
    }

    @Test func theQuestionIsShownAndTakenAway() {
        let (quit, _) = coordinator(confirm: true)
        var shown: [Bool] = []
        quit.show = { shown.append($0) }
        _ = quit.shouldTerminate()
        quit.cancel()
        _ = quit.shouldTerminate()
        quit.quit()
        #expect(shown == [true, false, true, false])
    }

    /// The question sits a level above the window, as its child, so it covers the window's sheets too (an attached sheet
    /// shares its window's level). Off every screen: the test window is borderless at -20,000 and never ordered front.
    @Test func theQuestionSitsAboveTheWindowAndItsSheets() async throws {
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 900, height: 600), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.close() }
        let (quit, _) = coordinator(confirm: true)
        let panel = QuitPanel()
        quit.show = { panel.show($0, quit: quit, over: window) }
        _ = quit.shouldTerminate()
        let shown = try #require(panel.shown)
        #expect(shown.level.rawValue > window.level.rawValue)
        #expect(shown.parent === window && shown.frame == window.frame && shown.canBecomeKey)
        #expect(shown.title == "Quit Ainkrad?", "VoiceOver names the dialog by its title")
        // It follows the window as it resizes.
        window.setFrame(CGRect(x: -20_000, y: -20_000, width: 1200, height: 800), display: false)
        #expect(await until { shown.frame == window.frame })
        // Full screen ended: the window moved Spaces without it, so it is put back over the window.
        window.removeChildWindow(shown)
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        let back = try #require(panel.shown)
        #expect(back.parent === window && back.frame == window.frame && !shown.isVisible)
        quit.cancel()
        #expect(panel.shown == nil && window.childWindows?.isEmpty != false)
    }

    // MARK: Lore's part

    private func opened(_ source: FakeLoreSource) async -> LoreModel {
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
        model.saver.settle = .milliseconds(20)
        model.start()
        await until { model.currentID == "today" }
        return model
    }

    @Test func loreWithNothingTypedHoldsNothing() async {
        let model = await opened(FakeLoreSource())
        var asked = false
        let work = model.workBeforeQuit(pageHoldsTyping: false) {
            asked = true
            return nil
        }
        #expect(work == nil && !asked, "no page is asked when it holds nothing")
    }

    @Test func thePageIsAskedOnlyWhileItHoldsTyping() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        let typed = model.text + "\nTyped right before quitting"
        let work = model.workBeforeQuit(pageHoldsTyping: true) { typed }
        #expect(work != nil)
        await work?()
        #expect(source.saved.contains { $0.id == "today" && $0.body == typed })
    }

    @Test func aSaveOnItsWayHoldsTheQuitUntilItLands() async {
        let source = FakeLoreSource()
        let model = await opened(source)
        source.saves = [.hold(then: nil)]
        model.edit(model.text + "\nOn its way")
        let work = model.workBeforeQuit(pageHoldsTyping: false) { nil }
        #expect(work != nil)
        let done = Task { await work?() }
        #expect(await until { !source.held.isEmpty })
        source.release()
        await done.value
        #expect(!model.saver.busy)
        #expect(model.workBeforeQuit(pageHoldsTyping: false) { nil } == nil, "landed: nothing holds the next quit")
    }

    @Test func thePageSaysWhenItHoldsTyping() {
        #expect(NoteEditorEvent(body: ["type": "typing", "holding": true]) == .typing(true))
        #expect(NoteEditorEvent(body: ["type": "typing", "holding": false]) == .typing(false))
    }

    // MARK: Pictures

    @Test(.enabled(if: Snapshots.on)) func theQuestionDrawsNightAndDay() async throws {
        let (quit, _) = coordinator(confirm: true)
        _ = quit.shouldTerminate()
        for night in [true, false] {
            let view = NSHostingView(
                rootView: QuitConfirmation(quit: quit).coreTheme().frame(width: 900, height: 560)
                    .background(night ? Color(white: 0.12) : Color(white: 0.86)))
            let rep = try await Snapshots.render(
                view, size: CGSize(width: 900, height: 560), appearance: night ? .darkAqua : .aqua)
            try Snapshots.save(rep, as: "quit-\(night ? "night" : "day")")
        }
        quit.cancel()
    }
}
