import AinkradKit
import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// Acting on terminals: keys and menus, moving around, split, rename, close and Undo, detach, the sheet, the AI Session tab, and failures said out loud.
@MainActor
struct TerminalActionTests: TerminalFixtures {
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

    @Test func numbersCycleAndSplitWalkTheRail() {
        let (model, scratch) = railModel()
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
        let (model, scratch) = railModel()
        scratch.defaults.set(true, forKey: Prefs.startInFocus.key)
        scratch.defaults.set(true, forKey: Prefs.hideRailOnOpen.key)
        model.open("a")
        #expect(model.focus && model.railHidden)
        model.toggleRail()
        #expect(!model.focus && !model.railHidden && !Prefs.railHidden.read(scratch.defaults))
        model.toggleRail()
        #expect(Prefs.railHidden.read(scratch.defaults))
    }

    @Test func aTerminalBesideOtherWindowsDoesNotStartInFocus() {
        let (model, scratch) = railModel()
        _ = scratch
        model.aloneOnScreen = { false }
        model.open("a")
        #expect(model.openID == "a" && !model.focus)
    }

    @Test func aNewTerminalIsSizedForTheWellItsScreenWillGive() {
        let (model, scratch) = model()
        _ = scratch
        #expect(model.openingSize == TerminalMetrics.openSize, "no screen yet")
        model.screenSize = CGSize(width: 1400, height: 900)
        model.aloneOnScreen = { false }
        let tiled = model.openingSize
        model.aloneOnScreen = { true }
        let focused = model.openingSize
        #expect(focused.cols > tiled.cols && focused.rows > tiled.rows)
        let well = TerminalOpenView.wellSize(screen: model.screenSize, focus: true, rail: true, split: false)
        #expect(well == CGSize(width: 1400 - Space.s1h * 2, height: 900 - Space.s1h * 2))
    }

    @Test func aSplitHalvesTheWidthANewTerminalStartsAt() {
        let (model, scratch) = model()
        _ = scratch
        model.aloneOnScreen = { false }
        model.screenSize = CGSize(width: 1400, height: 900)
        model.open("a", fromList: false)
        let whole = model.openingSize
        model.toggleSplit()
        let half = model.openingSize
        #expect(half.cols <= whole.cols / 2 && half.rows < whole.rows)
    }

    @Test func textSetByAnAssistiveToolIsTypedIntoTheShell() {
        let (surface, typed) = assistive()
        defer { surface.stop() }
        surface.container.setAccessibilitySelectedText("ls -la")
        surface.container.setAccessibilityValue(read(surface) + "pwd")
        #expect(typed() == ["ls -la", "pwd"])
    }

    @Test func outputArrivingBetweenTheReadAndTheWriteIsNeverTyped() {
        let (surface, typed) = assistive()
        defer { surface.stop() }
        surface.feed(Data("rm -rf build\r\n".utf8), history: false)
        let seen = read(surface)
        surface.feed(Data("done\r\n".utf8), history: false)
        surface.container.setAccessibilityValue(seen + "pwd")
        #expect(typed() == ["pwd"])
    }

    @Test func aScreenLineSetAsSelectedTextIsNeverTypedBack() {
        let (surface, typed) = assistive()
        defer { surface.stop() }
        surface.feed(Data("rm -rf build\r\n".utf8), history: false)
        _ = read(surface)
        surface.container.setAccessibilitySelectedText("rm -rf build")
        surface.container.setAccessibilitySelectedText("ls")
        #expect(typed() == ["ls"])
    }

    @Test func aValueThatDoesNotStartWithWhatWasReadIsTypedOnlyAsOneLine() {
        let (surface, typed) = assistive()
        defer { surface.stop() }
        let seen = read(surface)
        surface.container.setAccessibilityValue("sudo " + seen)
        surface.container.setAccessibilityValue("echo one\necho two")
        surface.container.setAccessibilityValue("ls")
        #expect(typed() == ["ls"])
    }

    @Test func aTrimmedScreenLineWithNewWordsTypesNothing() {
        let (surface, typed) = assistive()
        defer { surface.stop() }
        surface.feed(Data("rm -rf build\r\n".utf8), history: false)
        _ = read(surface)
        surface.container.setAccessibilityValue("rm -rf build pwd")
        // A write of its own in between doesn't make the screen's line typable.
        surface.container.setAccessibilityValue("ls")
        surface.container.setAccessibilityValue("rm -rf build")
        #expect(typed() == ["ls"])
    }

    @Test func theScreenSetAfterAShortWriteOfItsOwnIsNeverTypedBack() {
        let (surface, typed) = assistive()
        defer { surface.stop() }
        surface.feed(Data("git status\r\nnothing to commit\r\n".utf8), history: false)
        let seen = read(surface)
        surface.container.setAccessibilityValue("git")
        surface.container.setAccessibilityValue(seen + "pwd")
        #expect(typed() == ["git"])
    }

    @Test func newlinesSetByAnAssistiveToolNeverPressReturn() {
        let (surface, typed) = assistive()
        defer { surface.stop() }
        surface.container.setAccessibilityValue(read(surface) + "a\nb\n")
        surface.container.setAccessibilitySelectedText("c\r\nd\te\n")
        #expect(typed() == ["a b ", "c  d e "])
    }

    @Test func controlCharactersSetByAnAssistiveToolAreDropped() {
        let (surface, typed) = assistive()
        defer { surface.stop() }
        surface.container.setAccessibilityValue("a\u{1b}\u{3}\u{4}\u{f}\u{7f}\u{9b}b")
        surface.container.setAccessibilitySelectedText("\u{3}")
        #expect(typed() == ["ab"])
    }

    @Test func aSecondWriteWithoutAReadTypesOnlyWhatIsNew() {
        let (surface, typed) = assistive()
        defer { surface.stop() }
        let seen = read(surface)
        surface.container.setAccessibilityValue(seen + "pwd")
        surface.container.setAccessibilityValue(seen + "pwd -P")
        #expect(typed() == ["pwd", " -P"])
    }

    @Test func aValueEqualToWhatWasReadTypesNothing() {
        let (surface, typed) = assistive()
        defer { surface.stop() }
        surface.feed(Data("done\r\n".utf8), history: false)
        surface.container.setAccessibilityValue(read(surface))
        #expect(typed().isEmpty)
    }

    @Test func aValueOverTheCapIsCut() {
        let (surface, typed) = assistive()
        defer { surface.stop() }
        surface.container.setAccessibilityValue(String(repeating: "a", count: TerminalSurface.textMost + 100))
        #expect(typed().joined().utf8.count == TerminalSurface.textMost)
    }

    /// A screen, and what has been typed into its shell.
    private func assistive() -> (TerminalSurface, () -> [String]) {
        let surface = TerminalSurface()
        var typed: [String] = []
        surface.onInput = { bytes, _ in typed.append(String(decoding: bytes, as: UTF8.self)) }
        return (surface, { typed })
    }

    /// What an assistive tool reads from the screen.
    private func read(_ surface: TerminalSurface) -> String {
        surface.container.accessibilityValue() as? String ?? ""
    }

    @Test func aNarrowWindowHasNoSplit() {
        let (model, scratch) = model()
        _ = scratch
        model.open("a", fromList: false)
        model.toggleSplit()
        #expect(model.splitID == "b")
        model.narrow = true
        #expect(model.splitID == nil)
        model.toggleSplit()
        #expect(model.splitID == nil)
        let split = TerminalMenus.more(model.item("a")!, model: model).first { $0.title == "Split in Two" }
        #expect(split?.enabled == false && split?.note == "Window too narrow")
    }

    @Test func theTerminalMenuSaysWhatSplitAndFocusDo() {
        let (model, scratch) = model(terminals: [
            terminal("a", age: 30), terminal("b", age: 20), terminal("e", age: 10, state: .ended),
        ])
        _ = scratch
        model.open("a", fromList: false)
        var menu = TerminalMenuState(model, open: true)
        #expect(menu.splitTitle == "Split in Two" && menu.splitEnabled && menu.focusTitle == "Enter Focus")
        model.toggleSplit()
        model.setFocus(true)
        menu = TerminalMenuState(model, open: true)
        #expect(menu.splitTitle == "Close the Split" && menu.splitEnabled && menu.focusTitle == "Leave Focus")
        model.setFocus(false)
        model.narrow = true
        let narrow = TerminalMenuState(model, open: true)
        #expect(!narrow.splitEnabled && narrow.splitTitle == "Split in Two (Window Too Narrow)")
        // 640: no rail, so nothing to hide, by menu or key.
        #expect(!TerminalMenus.more(model.item("a")!, model: model).contains { $0.title.hasSuffix("Sidebar") })
        let hidden = model.railHidden
        model.toggleRail()
        #expect(model.railHidden == hidden)
        model.narrow = false
        model.open("e", fromList: false)
        let ended = TerminalMenuState(model, open: true)
        #expect(!ended.splitEnabled && ended.splitTitle == "Split in Two (Terminal Ended)")
        model.back()
        #expect(TerminalMenuState(model, open: false).splitTitle == "Split in Two (No Terminal Open)")
    }

    @Test func theFocusedPaneIsTheOneSelectedAndTheOneKept() {
        let (model, scratch) = model()
        _ = scratch
        model.open("a", fromList: false)
        model.toggleSplit()
        #expect(model.current?.id == "a")
        model.paneID = "b"
        #expect(model.current?.id == "b")
        model.toggleSplit()
        #expect(model.openID == "b" && model.splitID == nil && model.paneID == "b")
    }

    @Test func theRowMenuOffersOnlyWhatDoesSomething() {
        let (model, scratch) = model()
        _ = scratch
        model.stores.terminals.edit("a") { $0.closesAt = now.addingTimeInterval(600) }
        model.stores.terminals.edit("b") {
            $0.closesAt = now.addingTimeInterval(600)
            $0.path = "/home/dev"
        }
        func titles(_ id: String) -> [String] { TerminalMenus.row(model.item(id)!, model: model).map(\.title) }
        #expect(!titles("a").contains("Copy Folder Path") && titles("b").contains("Copy Folder Path"))
        #expect(titles("a").contains("Keep Open"))
        model.open("a", fromList: false)
        #expect(!titles("a").contains("Keep Open") && titles("b").contains("Keep Open"))
        // From the rail, Open shows it in place: a split stays a split, and Settings' Start in Focus doesn't apply.
        model.defaults.set(true, forKey: Prefs.startInFocus.key)
        model.toggleSplit()
        #expect(model.splitID == "b")
        TerminalMenus.row(model.item("c")!, model: model).first { $0.title == "Open" }?.run()
        #expect(model.splitID != nil && !model.focus && [model.openID, model.splitID].contains("c"))
    }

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

    @Test func commandWOnAnEndedTerminalClosesIt() {
        let (model, scratch) = model(core: deadCore, terminals: [terminal("e", age: 10, state: .ended)])
        _ = scratch
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        model.open("e", fromList: false)
        model.detach()
        #expect(model.item("e") == nil && toasts == ["Closed “e”"])
    }

    @Test func wordsFollowTheShortcutsAndTheProbeKeepsNoScreenText() {
        #expect(TerminalList.either(["studio-mac", "lab-box", "build-box"]) == "studio-mac, lab-box or build-box")
        #expect(Keys.of(.newTerminal) == " (\(ShellShortcut.newTerminal.keys))")
        #if DEBUG
        let surface = TerminalSurface()
        surface.feed(Data("secret".utf8), history: false)
        #expect(surface.probe["textTail"] == nil && surface.probe["textLength"] as? Int == 6)
        #endif
    }

    @Test func aRefusedRenameRevertsAndAnUnchangedOneChangesNothing() async throws {
        let (model, scratch) = model(core: deadCore)
        _ = scratch
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        // The shell's own title shows; Return on it unchanged pins nothing.
        model.stores.terminalLines.apply(.init(id: "a", text: "ok", shellTitle: "vim notes.md"))
        model.rename("a", to: "vim notes.md")
        #expect(model.stores.terminals["a"]?.title == "a" && toasts.isEmpty)
        model.rename("b", to: "deploy")
        #expect(model.stores.terminals["b"]?.title == "deploy")
        try await until { !toasts.isEmpty }
        #expect(model.stores.terminals["b"]?.title == "b" && toasts.first?.hasPrefix("Unable to rename") == true)
    }

    @Test func undoAfterCloseOpensItAgainUnderItsEndedBar() {
        let (model, scratch) = model(
            core: deadCore, terminals: [terminal("a", age: 30), terminal("e", age: 10, state: .ended)])
        _ = scratch
        var toasts: [ToastItem] = []
        model.showToast = { toasts.append($0) }
        model.open("e", fromList: false)
        model.remove("e", undo: true)
        #expect(model.item("e") == nil && model.openID == nil)
        if case .undo(let undo) = toasts.last?.action { undo() } else { Issue.record("no Undo") }
        #expect(model.item("e") != nil && model.openID == "e" && model.listed.contains { $0.id == "e" })
    }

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

    @Test func keepOpenAndCloseSayWhenTheyFail() async throws {
        let (model, scratch) = model(
            core: deadCore, terminals: [terminal("a", age: 30), terminal("e", age: 10, state: .ended)])
        _ = scratch
        var toasts: [ToastItem] = []
        model.showToast = { toasts.append($0) }
        model.keepOpen("a")
        try await until { !toasts.isEmpty }
        #expect(toasts.map(\.message) == ["Unable to keep it open. Check the Core icon in the top bar."])
        toasts.removeAll()
        model.remove("e", undo: false)
        try await until { !toasts.isEmpty }
        #expect(model.item("e") != nil && toasts.first?.message.hasPrefix("Unable to close “e”") == true)
    }

    @Test func theSheetOffersNoRepolessProjectAndForgetsOnlyAnotherMachinesSessionPick() throws {
        let at = Date(timeIntervalSince1970: 0)
        let empty = Project(
            id: "p0", name: "Sketch", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at,
            repos: [])
        let web = Project(
            id: "p1", name: "Harbor", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at,
            repos: [
                .init(id: "r", name: "web", repoUrl: "https://github.com/o/web", defaultBranch: "main", position: 0)
            ]
        )
        let (model, scratch) = model(projects: [empty, web])
        _ = scratch
        var draft = NewTerminalDraft(machine: "m1")
        draft.kind = .project
        let picks = NewTerminalSheet.choices(draft, model: model)
        let sketch = try #require(picks.first { $0.id == "p0" })
        #expect(!sketch.ready && sketch.detail == "No repo yet: open it in the home folder")
        #expect(picks.first { $0.id == "p1/web" }?.ready == true)
        draft.pick = "p1/web"
        draft.choose(machine: "m1")
        #expect(draft.pick == "p1/web")
        // A project doesn't depend on the machine: the pick stays, and the list is the same on any machine.
        draft.choose(machine: "m2")
        #expect(draft.pick == "p1/web" && draft.machine == "m2" && draft.step == .folder)
        #expect(NewTerminalSheet.choices(draft, model: model).map(\.id) == picks.map(\.id))
        // An AI Session's worktree lives on one machine: another machine drops that pick.
        draft.kind = .session
        draft.pick = "s1"
        draft.choose(machine: "m3")
        #expect(draft.pick == nil && draft.machine == "m3")
    }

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

    @Test func theSessionTabAsksAgainOnceItsTerminalIsDeleted() throws {
        let folder = Components.Schemas.TerminalFolder(kind: .session, id: "s1")
        let (model, scratch) = model(terminals: [terminal("p", age: 10, folder: folder)])
        _ = scratch
        model.askedPanel.insert("s1")
        model.askedPanel.insert("s2")
        model.makingPanel.insert("s2")
        model.stores.terminals.remove("p")
        model.heard(
            try Event(
                json: Data(
                    #"{"seq":1,"at":"2026-12-16T10:00:00Z","kind":"terminal.deleted","subject":"p","data":{"id":"p"}}"#
                        .utf8)))
        #expect(model.askedPanel == ["s2"])
    }
}
