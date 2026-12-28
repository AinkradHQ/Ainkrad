import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// New Window (⇧⌘N): Terminals and AI Sessions open more windows, each with its own model; every other app keeps one.
/// Opening a terminal or an AI Session starts in Focus unless Settings say otherwise.
@MainActor
struct WindowCopiesTests {
    @Test func aWindowIsNamedByItsAppAndNumber() {
        #expect(AppWindow(.terminals, copy: 2).rawValue == "terminals~2")
        #expect(AppWindow(rawValue: "terminals~2") == AppWindow(.terminals, copy: 2))
        #expect(AppWindow(rawValue: "sessions") == .sessions)
        #expect(AppWindow(rawValue: "projects~2") == nil, "only Terminals and AI Sessions have more windows")
        #expect(AppWindow(rawValue: "terminals~0") == nil && AppWindow(rawValue: "terminals~x") == nil)
        #expect(AppWindow(.sessions, copy: 3).title == "AI Sessions 3")
    }

    @Test func newWindowTakesTheFirstFreeNumber() {
        var strip = Strip()
        strip.open(.terminals)
        strip.open(strip.newWindow(of: .terminals))
        strip.open(strip.newWindow(of: .terminals))
        #expect(strip.focused == AppWindow(.terminals, copy: 3))
        strip.close(AppWindow(.terminals, copy: 2))
        #expect(strip.newWindow(of: .terminals) == AppWindow(.terminals, copy: 2), "a closed number is used again")
    }

    @Test func aWindowKeepsItsNameUntilItCloses() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.terminals)
        shell.newWindow()
        let second = AppWindow(.terminals, copy: 2)
        shell.rename(second, to: "  API logs ")
        #expect(shell.title(second) == "API logs" && shell.title(.terminals) == "Terminals")
        shell.rename(second, to: " ")
        #expect(shell.title(second) == "Terminals 2", "a blank name gives back the app's")
        shell.rename(second, to: "Builds")
        shell.close(second)
        shell.rename(second, to: "Builds")
        shell.newWindow()
        #expect(shell.title(second) == "Terminals 2", "a closed window's name goes with it")
    }

    @Test func newWindowOpensAnotherOfTheAppInFrontOnly() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.terminals)
        shell.run(.newWindow)
        #expect(shell.strip.focused == AppWindow(.terminals, copy: 2) && shell.route == .terminals)
        // Go → Terminals and ⌘T stay on the Terminals window in front.
        #expect(shell.window(for: .terminals) == AppWindow(.terminals, copy: 2))
        shell.go(.projects)
        #expect(shell.window(for: .terminals) == .terminals, "from another app: its first open window")
        shell.run(.newWindow)
        #expect(shell.strip.openApps.filter { $0.app == .projects }.count == 1 && shell.toast != nil)
    }

    @Test func eachWindowHasItsOwnModelUntilItCloses() async {
        let scratch = Scratch()
        let shell = ShellModel(defaults: scratch.defaults)
        let first = TerminalsModel(stores: CoreStores(), defaults: scratch.defaults) { nil }
        let windows = AppWindows.over(shell, first)
        shell.go(.terminals)
        shell.newWindow()
        let second = AppWindow(.terminals, copy: 2)
        let copy = windows.terminals(second)
        #expect(copy !== first && windows.terminals(second) === copy && windows.terminals(.terminals) === first)
        #expect(windows.frontTerminals === copy && windows.allTerminals.count == 2)
        #expect(windows.sessions(AppWindow(.sessions, copy: 2)) !== windows.sessions)
        shell.close(second)
        #expect(await until { windows.allTerminals.count == 1 }, "a closed window's model goes")
        #expect(windows.frontTerminals === first)
    }

    @Test func eachAISessionsWindowDrawsItsPanelWithItsOwnTerminals() {
        let scratch = Scratch()
        let shell = ShellModel(defaults: scratch.defaults)
        let first = TerminalsModel(stores: CoreStores(), defaults: scratch.defaults) { nil }
        let windows = AppWindows.over(shell, first)
        let second = AppWindow(.sessions, copy: 2)
        #expect(windows.panelTerminals(.sessions) === first, "the first window's panel shares Terminals' model")
        let panel = windows.panelTerminals(second)
        #expect(panel !== first && windows.panelTerminals(second) === panel)
        #expect(windows.allTerminals.contains { $0 === panel }, "Core's events reach the panel too")
    }

    @Test func newAISessionGoesToTheWindowItBringsForward() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.run(.newSession)
        #expect(shell.newSessionWindow == .sessions)
        shell.newWindow()
        shell.run(.newSession)
        #expect(shell.newSessionWindow == AppWindow(.sessions, copy: 2) && shell.newSessionRequest == 2)
    }

    @Test func aWindowAskedForWhileLockedOpensOnUnlock() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.terminals)
        shell.newWindow()
        shell.go(.projects)
        shell.locked = true
        shell.open(AppWindow(.terminals, copy: 2))
        shell.locked = false
        #expect(shell.strip.focused == AppWindow(.terminals, copy: 2))
    }

    @Test func newWindowWorksOverTheSettingsOverlay() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.terminals)
        shell.settingsOpen = true
        shell.run(.newWindow)
        #expect(!shell.settingsOpen && shell.strip.focused == AppWindow(.terminals, copy: 2))
    }

    @Test func aClosedAISessionsWindowHandsItsQueueToTheFirst() async {
        let scratch = Scratch()
        let shell = ShellModel(defaults: scratch.defaults)
        let first = TerminalsModel(stores: CoreStores(), defaults: scratch.defaults) { nil }
        let windows = AppWindows.over(shell, first)
        let at = Date(timeIntervalSince1970: 0)
        windows.sessions.stores.sessions.load([
            Session(
                id: "a", projectId: "p1", runnerId: "r", agent: "claude", title: "Task", state: .working, branch: "b",
                branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil,
                archived: false, createdAt: at, updatedAt: at)
        ])
        shell.go(.sessions)
        shell.newWindow()
        let second = AppWindow(.sessions, copy: 2)
        let copy = windows.sessions(second)
        copy.selection = "a"
        copy.reply = "Also add tests"
        await copy.sendReply()
        #expect(copy.waiting("a").first?.queued == true, "the agent is busy: it waits")
        shell.close(second)
        #expect(await until { windows.sessions.waiting("a").map(\.text) == ["Also add tests"] }, "never dropped")
    }

    @Test func aBellStillNotifiesWhenNoWindowInFrontShowsIt() {
        let (model, scratch) = Terminals().model()
        var rang: [String] = []
        model.notifyBell = { rang.append($0.id) }
        _ = AppWindows.over(ShellModel(defaults: scratch.defaults), model).quietWhenSeen(model)
        model.rang("a")
        #expect(rang == ["a"])
    }

    @Test func newWindowLeavesSettingsOpenWhereItCannotOpenOne() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.projects)
        shell.settingsOpen = true
        shell.run(.newWindow)
        #expect(shell.settingsOpen && shell.toast != nil)
    }

    @Test func aNewWindowLeavesAnEarlierNewSessionUnanswered() {
        let scratch = Scratch()
        let sessions = SessionsModel(stores: CoreStores(), defaults: scratch.defaults, remembers: false) { nil }
        sessions.selection = "s1"
        sessions.answerNewSession(3, starts: false)
        sessions.answerNewSession(3)
        #expect(sessions.selection == "s1", "request 3 was before the window: no start screen")
        sessions.answerNewSession(4)
        #expect(sessions.selection == nil, "a new request is answered")
    }

    @Test func openingAnAISessionStartsInFocus() {
        let scratch = Scratch()
        let sessions = SessionsModel(stores: CoreStores(), defaults: scratch.defaults, remembers: false) { nil }
        sessions.show("s1")
        #expect(sessions.selection == "s1" && sessions.sidebarHidden, "on by default: the list hides")
        sessions.toggleSidebar()
        scratch.defaults.set(false, forKey: Prefs.sessionsStartInFocus.key)
        sessions.show("s2")
        #expect(sessions.selection == "s2" && !sessions.sidebarHidden, "off: the list stays")
    }

    @Test func openingATerminalStartsInFocusByDefault() {
        let model = TerminalsModel(stores: CoreStores(), defaults: Scratch().defaults) { nil }
        model.open("t1")
        #expect(model.focus)
    }
}

/// The Terminals tests' made-up machine and terminals.
private struct Terminals: TerminalFixtures {}
