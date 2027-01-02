import AinkradKit
import AinkradUI
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

@MainActor
struct ShellModelTests {
    private let updates = UpdatesModel(stores: CoreStores()) { nil }

    private func items(_ n: Int) -> [ShellItem] { (0..<n).map { ShellItem(id: "\($0)", title: "t\($0)", detail: "") } }

    @Test func aScreenAskedForWhileLockedOpensOnUnlock() {
        let other = Scratch()
        let shell = ShellModel(defaults: other.defaults)
        shell.locked = true
        shell.go(.sessions)
        #expect(shell.route != .sessions)
        shell.locked = false
        #expect(shell.route == .sessions)
    }

    @Test func noKeyAnswersUnderAMenuOrTheOverview() {
        let scratch = Scratch()
        let shell = ShellModel(defaults: scratch.defaults)
        shell.go(.projects)
        #expect(shell.answersKeys(Route.projects) && shell.answersKeys(AppWindow.projects))
        shell.openMenu = .asks
        #expect(!shell.answersKeys(Route.projects) && !shell.answersKeys(AppWindow.projects))
        shell.openMenu = nil
        shell.toggleOverview()
        #expect(shell.strip.overview && !shell.answersKeys(AppWindow.projects))
    }

    @Test func unknownCountsStayQuiet() {
        let shell = ShellModel()
        #expect(shell.link == .notConnected)
        #expect(StatusLook(.machines, shell, updates).mark == nil && StatusLook(.running, shell, updates).badge == 0)
        #expect(StatusLook(.asks, shell, updates).label == "Nothing needs you")
    }

    @Test func runningSessionsShowTheirCount() {
        let shell = ShellModel()
        shell.running = items(1)
        #expect(StatusLook(.running, shell, updates).label == "1 AI Session running")
        #expect(StatusLook(.running, shell, updates).badge == 1)
        shell.running = items(3)
        #expect(StatusLook(.running, shell, updates).label == "3 AI Sessions running")
        #expect(StatusLook(.running, shell, updates).badge == 3)
        shell.running = []
        #expect(StatusLook(.running, shell, updates).badge == 0)
    }

    @Test func theBellMarksAndRingsWhenSomethingNeedsYou() {
        let shell = ShellModel()
        #expect(StatusLook(.asks, shell, updates).mark == nil && !StatusLook(.asks, shell, updates).ring)
        shell.asks = items(1)
        #expect(StatusLook(.asks, shell, updates).mark == GlassInk.red && StatusLook(.asks, shell, updates).ring)
    }

    @Test func coreMarksOnlyWhenInTrouble() {
        let shell = ShellModel()
        let marks: [(CoreLink, Color?)] = [
            (.notConnected, nil), (.connected, nil), (.reconnecting, GlassInk.amber), (.updateCore, GlassInk.red),
        ]
        for (link, mark) in marks {
            shell.link = link
            #expect(StatusLook(.core, shell, updates).mark == mark, "\(link)")
        }
    }

    @Test func machinesMarkOnlyWhenSomeAreOffline() {
        let shell = ShellModel()
        shell.machinesTotal = 2
        shell.machinesOnline = 2
        #expect(StatusLook(.machines, shell, updates).mark == nil)
        shell.machinesOnline = 1
        #expect(StatusLook(.machines, shell, updates).mark == GlassInk.amber)
        shell.machinesOnline = 0
        #expect(StatusLook(.machines, shell, updates).mark == GlassInk.red)
    }

    @MainActor private final class Sent { var all: [Bool] = [] }

    @Test func aSecondClickOnAnAnswerSendsNothing() async throws {
        let shell = ShellModel(defaults: Scratch().defaults)
        let sent = Sent()
        shell.answerAsk = { _, _, allow in
            sent.all.append(allow)
            return nil
        }
        shell.perform(.answer(id: "s1", ask: "a1", allow: true))
        #expect(shell.answering == ["s1/a1"], "its buttons wait")
        shell.perform(.answer(id: "s1", ask: "a1", allow: false))
        // Request ids are counted per session: another session's "a1" is another request.
        shell.perform(.answer(id: "s2", ask: "a1", allow: true))
        for _ in 0..<300 where !shell.answering.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(sent.all == [true, true])
    }

    @Test func settingsOpenOnThePageAskedFor() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.showSettings(.decisions)
        #expect(shell.settingsOpen && shell.settings.page == .decisions)
    }

    @Test func aWaitingDecisionOpensTheBellNotAISessions() {
        #expect(!Greeting.opensBell(items(2)))
        let decision = ShellItem(id: "d", title: "t", detail: "", decision: "d1")
        #expect(Greeting.opensBell(items(1) + [decision]))
    }

    @Test func aDropOnNothingFloatsBackAndOnAWindowStacks() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.sessions)
        shell.go(.projects)
        shell.stripSize = CGSize(width: 1440, height: 900)
        shell.dragging(.projects, by: .zero, at: CGPoint(x: -100, y: 450))
        shell.endDrag()
        #expect(shell.strip.columns.count == 2 && shell.drag == nil)
        shell.dragging(.projects, by: .zero, at: CGPoint(x: 360, y: 20))
        #expect(shell.dropTarget?.action == .stack(onto: 0))
        shell.endDrag()
        #expect(shell.strip.columns.map(\.apps) == [[.sessions, .projects]])
    }

    private func undo(_ shell: ShellModel) {
        guard case .undo(let run) = shell.toast?.action else { return }
        run()
    }

    @Test func aFourthWindowSaysItMovedAndUndoTakesItBack() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.sessions)
        shell.go(.projects)
        shell.go(.machines)
        #expect(shell.toast == nil)
        shell.go(.brain)
        #expect(shell.toast?.message == "Brain moved to screen 3")
        undo(shell)
        #expect(shell.strip.tabs == [.sessions, .projects, .machines] && !shell.strip.openApps.contains(.brain))
    }

    @Test func undoAfterTwoWidthStepsPutsTheNeighbourBack() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.sessions)
        shell.go(.projects)
        shell.go(.machines)
        shell.focusWindow(.sessions)
        let before = shell.strip.columns
        shell.cycleWidth()
        shell.cycleWidth()
        #expect(shell.toast?.message == "Machines moved to screen 3")
        undo(shell)
        #expect(shell.strip.columns == before)
    }

    @Test func theToastNamesTheWindowThatChangedScreen() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.sessions)
        shell.go(.projects)
        shell.cycleWidth()
        shell.cycleWidth()
        #expect(shell.toast?.message == "Projects moved to screen 3")
    }

    @Test func changingANewWindowsWidthNeverOffersToCloseIt() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.sessions)
        shell.go(.projects)
        shell.go(.machines)
        shell.go(.brain)
        shell.cycleWidth()
        #expect(shell.toast == nil && shell.strip.openApps.contains(.brain))
    }

    @Test func undoLeavesTheOverviewOpen() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.sessions)
        shell.go(.projects)
        shell.go(.machines)
        shell.go(.brain)
        shell.toggleOverview()
        undo(shell)
        #expect(shell.strip.overview && !shell.strip.openApps.contains(.brain))
    }

    @Test func arrangingAgainEndsTheOfferToUndo() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.sessions)
        shell.go(.projects)
        shell.go(.machines)
        shell.go(.brain)
        shell.close(.sessions)
        #expect(shell.toast == nil)
    }

    @Test func aTabInFullScreenSwapsTheFullScreenWindow() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.sessions)
        shell.go(.projects)
        shell.toggleZoom()
        shell.focusWindow(.sessions)
        #expect(shell.strip.zoomed == .sessions && shell.route == .sessions)
    }

    @Test func screenKeysWaitWhileAnOverlayCoversTheStrip() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.projects)
        shell.go(.machines)
        shell.launcherOpen = true
        shell.focusNext(-1)
        shell.toggleZoom()
        #expect(shell.route == .machines && shell.strip.zoomed == nil)
        shell.launcherOpen = false
        shell.focusNext(-1)
        #expect(shell.route == .projects)
    }

    @Test func answeringRemovesTheQuestionAndClosesTheLauncher() async {
        let shell = ShellModel()
        shell.asks = items(2)
        shell.asks?[0].request = "ask-0"
        shell.launcherOpen = true
        let sent = AsyncStream<(String, String, Bool)>.makeStream()
        shell.answerAsk = { id, request, allow in
            sent.continuation.yield((id, request, allow))
            return nil
        }
        shell.perform(.answer(id: "0", ask: "ask-0", allow: true))
        #expect(!shell.launcherOpen)
        var iterator = sent.stream.makeAsyncIterator()
        let answer = await iterator.next()
        #expect(answer?.0 == "0" && answer?.1 == "ask-0" && answer?.2 == true)
        #expect(await until { shell.asks?.map(\.id) == ["1"] })
    }

    @Test func aRefusedAnswerLeavesTheQuestionOnTheBell() async {
        let shell = ShellModel()
        shell.asks = items(1)
        shell.asks?[0].request = "ask-0"
        shell.answerAsk = { _, _, _ in "It asks something else now." }
        shell.perform(.answer(id: "0", ask: "ask-0", allow: true))
        #expect(await until { shell.toast != nil })
        #expect(shell.asks?.map(\.id) == ["0"])
    }

    @Test func openingASessionGoesToAISessions() {
        let shell = ShellModel()
        var opened: String?
        shell.openSession = { opened = $0 }
        shell.perform(.openSession(id: "ses_1"))
        #expect(opened == "ses_1")
        #expect(shell.route == .sessions)
    }

    @Test func goingSomewhereClosesOverlays() {
        let shell = ShellModel()
        shell.openMenu = .asks
        shell.launcherOpen = true
        #expect(shell.openMenu == nil)
        shell.openMenu = .core
        #expect(!shell.launcherOpen)
        shell.go(.projects)
        #expect(shell.route == .projects && !shell.launcherOpen)
    }

    @Test func greetingFollowsTheTimeOfDay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let date = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 9))!
        #expect(ShellModel.greeting(date, calendar: cal) == "Good morning")
        let late = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 23))!
        #expect(ShellModel.greeting(late, calendar: cal) == "Good evening")
    }
}

@MainActor
struct SettingsPlaceTests {
    private let scratch = Scratch()

    private func shell(_ place: SettingsPlace?) -> ShellModel {
        if let place { scratch.defaults.set(place.rawValue, forKey: SettingsPlace.key) }
        return ShellModel(defaults: scratch.defaults)
    }

    @Test func commandCommaTogglesTheOverlay() {
        let shell = shell(.overlay)
        shell.toggleSettings()
        #expect(shell.settingsOpen)
        shell.toggleSettings()
        #expect(!shell.settingsOpen)
    }

    @Test func commandCommaTogglesTheWindow() {
        let shell = shell(.window)
        shell.toggleSettings()
        #expect(shell.route == .settings)
        shell.toggleSettings()
        #expect(shell.route == .home && !shell.strip.openApps.contains(.settings))
    }

    @Test func settingsOpenAsTheOverlayByDefault() {
        let shell = shell(nil)
        shell.openMenu = .core
        shell.go(.settings)
        #expect(shell.settingsOpen && shell.strip.columns.isEmpty && shell.openMenu == nil)
        shell.closeFront()
        #expect(!shell.settingsOpen)
    }

    @Test func theWindowChoiceOpensThemOnTheStrip() {
        let shell = shell(.window)
        shell.go(.settings)
        #expect(!shell.settingsOpen && shell.route == .settings)
        shell.closeFront()
        #expect(shell.route == .home)
    }

    @Test func openInAWindowMovesTheOverlayToTheStrip() {
        let shell = shell(nil)
        shell.go(.settings)
        shell.openSettingsWindow()
        #expect(!shell.settingsOpen && shell.route == .settings)
    }
}
