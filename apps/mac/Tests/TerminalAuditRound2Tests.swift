import AinkradKit
import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// The fixes from the second Terminals audit (Docs/Audits/2026-12-16-terminals-e2e-audit.md), by U-id.
@MainActor
struct TerminalAuditRound2Tests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A Core nobody answers at: every call fails at once.
    private var deadCore: CoreConnection {
        CoreConnection(endpoint: try! CoreEndpoint("http://127.0.0.1:9"), token: "t")
    }

    private func model(
        core: CoreConnection? = nil, terminals: [Terminal]? = nil, projects: [Project] = []
    ) -> (TerminalsModel, Scratch) {
        let scratch = Scratch()
        let stores = CoreStores()
        stores.runners.load([
            Runner(
                id: "m1", name: "lab-box", platform: "linux-x86_64", online: true, agents: [], version: "1",
                lastSeenAt: now),
            Runner(
                id: "m2", name: "old-mac", platform: "macos-arm64", online: false, agents: [], version: "1",
                lastSeenAt: now),
        ])
        stores.projects.load(projects)
        stores.terminals.load(terminals ?? [terminal("a", age: 30), terminal("b", age: 20), terminal("c", age: 10)])
        return (TerminalsModel(stores: stores, defaults: scratch.defaults) { core }, scratch)
    }

    private func terminal(
        _ id: String, age: TimeInterval, state: Terminal.StatePayload = .running,
        folder: Components.Schemas.TerminalFolder = .init(kind: .home)
    ) -> Terminal {
        Terminal(
            id: id, runnerId: "m1", folder: folder, title: id, state: state, lastLine: nil,
            reason: state == .ended ? .exited : nil, exitCode: state == .ended ? 3 : nil,
            createdAt: now.addingTimeInterval(-age), updatedAt: now)
    }

    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: U-2: Undo after Close shows it again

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

    // MARK: U-3: the bell never sticks on what you see, nor hides Ended or Paused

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

    // MARK: U-4, U-14: rename

    @Test func aRefusedRenameRevertsAndAnUnchangedOneChangesNothing() async throws {
        let (model, scratch) = model(core: deadCore)
        _ = scratch
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        // The shell's own title shows; Return on it unchanged pins nothing.
        model.stores.terminalLines.apply(.init(id: "a", text: "ok", title: "vim notes.md"))
        model.rename("a", to: "vim notes.md")
        #expect(model.stores.terminals["a"]?.title == "a" && toasts.isEmpty)
        model.rename("b", to: "deploy")
        #expect(model.stores.terminals["b"]?.title == "deploy")
        try await until { !toasts.isEmpty }
        #expect(model.stores.terminals["b"]?.title == "b" && toasts.first?.hasPrefix("Unable to rename") == true)
    }

    // MARK: U-5, U-15, U-29: the sheet

    @Test func theSheetOffersNoRepolessProjectAndForgetsAnotherMachinesPick() throws {
        let at = Date(timeIntervalSince1970: 0)
        let empty = Project(
            id: "p0", name: "Sketch", repoUrl: nil, defaultBranch: nil, runnerId: "m1", createdAt: at, updatedAt: at,
            repos: [])
        let web = Project(
            id: "p1", name: "Harbor", repoUrl: nil, defaultBranch: nil, runnerId: "m1", createdAt: at, updatedAt: at,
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
        draft.choose(machine: "m2")
        #expect(draft.pick == nil && draft.machine == "m2" && draft.step == .folder)
    }

    // MARK: U-6, U-9, U-16: the row menu

    @Test func theRowMenuOffersOnlyWhatDoesSomething() {
        let (model, scratch) = model()
        _ = scratch
        model.stores.terminals.edit("a") { $0.closesAt = now.addingTimeInterval(600) }
        model.stores.terminals.edit("b") {
            $0.closesAt = now.addingTimeInterval(600)
            $0.path = "/home/ahmed"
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

    @Test func commandWOnAnEndedTerminalClosesIt() {
        let (model, scratch) = model(core: deadCore, terminals: [terminal("e", age: 10, state: .ended)])
        _ = scratch
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        model.open("e", fromList: false)
        model.detach()
        #expect(model.item("e") == nil && toasts == ["Closed “e”"])
    }

    // MARK: U-7, U-8: the menu bar's Terminal menu, and 640

    @Test func theTerminalMenuSaysWhatSplitAndFocusDo() {
        let (model, scratch) = model(terminals: [
            terminal("a", age: 30), terminal("b", age: 20), terminal("e", age: 10, state: .ended),
        ])
        _ = scratch
        model.open("a", fromList: false)
        var menu = TerminalMenuState(model, open: true)
        #expect(menu.splitTitle == "Split in Two" && menu.splitEnabled && menu.focusTitle == "Focus")
        model.toggleSplit()
        model.setFocus(true)
        menu = TerminalMenuState(model, open: true)
        #expect(menu.splitTitle == "Close the Split" && menu.splitEnabled && menu.focusTitle == "Leave Focus")
        model.setFocus(false)
        model.narrow = true
        #expect(!TerminalMenuState(model, open: true).splitEnabled)
        // 640: no rail, so nothing to hide, by menu or key.
        #expect(!TerminalMenus.more(model.item("a")!, model: model).contains { $0.title.hasSuffix("Sidebar") })
        let hidden = model.railHidden
        model.toggleRail()
        #expect(model.railHidden == hidden)
        model.narrow = false
        model.open("e", fromList: false)
        #expect(!TerminalMenuState(model, open: true).splitEnabled)
    }

    // MARK: U-12, U-32: a split's focused pane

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

    // MARK: U-13: only screens in view hold a socket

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

    // MARK: U-17: the AI Session tab after its terminal is deleted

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

    // MARK: U-18, U-19: say what failed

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

    @Test func typingWhileTheLinkIsDownSaysItWasNotSent() {
        let link = TerminalLink(id: "t", open: { _ in throw URLError(.cancelled) }, engine: StubEngine())
        var said = 0
        link.onUnsent = { said += 1 }
        link.handle(.reconnecting(wait: .zero, machineOffline: false))
        link.send(Data("ls\r".utf8))
        link.send(Data("ls\r".utf8))
        #expect(said == 1)
    }

    // MARK: U-21: the empty state

    @Test func theEmptyStateNamesOnlyMachinesThatCanOpenAShell() {
        let (model, scratch) = model(terminals: [])
        _ = scratch
        #expect(TerminalList.emptyLine(model.machines).hasPrefix("Open a shell on lab-box. "))
        let off = [TerminalMachine(id: "m2", name: "old-mac", online: false, isMac: true)]
        #expect(TerminalList.emptyLine(off).hasPrefix("Your machines are offline."))
    }

    // MARK: U-25, U-26: sizes

    @Test func anEndedTerminalFillsItsWellAgain() {
        let engine = StubEngine()
        let link = TerminalLink(id: "t", open: { _ in throw URLError(.cancelled) }, engine: engine)
        link.handle(.size(cols: 120, rows: 34, mine: false))
        #expect(link.letterbox != nil)
        link.handle(.exited(TerminalExit(reason: "exited", code: 3)))
        #expect(link.letterbox == nil && engine.modes.last == .fill)
    }

    @Test func aWellStillSettlingSendsItsSizeOnce() async throws {
        let engine = StubEngine()
        let link = TerminalLink(id: "t", open: { _ in throw URLError(.cancelled) }, engine: engine)
        // The pane is still animating in: a fit is waiting to settle when the attach comes.
        engine.onFit?(56, 37)
        link.handle(.attached(resumed: false))
        try await until { link.settles == 1 }
        #expect(link.sentSizes == ["100x30 fit"])
    }

    // MARK: U-11: the letterbox is as wide as the size

    @Test func theLetterboxHoldsEveryColumnOfTheSize() async throws {
        let surface = TerminalSurface()
        surface.apply(TerminalStyle())
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1600, height: 1000), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = surface.view
        surface.layoutMode(.letterbox(cols: 100, rows: 30))
        surface.layoutNow()
        try await Task.sleep(for: .milliseconds(100))
        #expect(surface.size.cols == 100 && surface.size.rows == 30)
    }

    // MARK: U-33: OSC 52 is capped

    @Test func aHugeClipboardWriteIsIgnored() {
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
        let huge = Data(repeating: UInt8(ascii: "a"), count: TerminalMetrics.osc52Most + 1).base64EncodedString()
        surface.feed(Data("\u{1b}]52;c;\(huge)\u{07}".utf8), history: false)
        #expect(board.string(forType: .string) == "before")
    }

    // MARK: U-10, U-31: pictures to /tmp for a look

    /// The open header at 640 and 900 (U-10), and the list's heading and empty state (U-31), in Night.
    @Test(arguments: [640, 900])
    func theHeaderNeverClipsThePlace(width: Int) async throws {
        let (model, scratch) = model()
        _ = scratch
        model.stores.terminals.edit("a") { $0.title = "harbor-web deploy" }
        model.open("a", fromList: false)
        let shell = ShellModel(defaults: scratch.defaults)
        let size = CGSize(width: width, height: 80)
        let view = NSHostingView(
            rootView: TerminalHeader(item: model.item("a")!, width: TerminalWidth(CGFloat(width)))
                .padding(Space.s3).frame(width: size.width, height: size.height)
                .background(Color(white: 0.12)).environment(model).environment(shell).coreTheme())
        try render(view, size: size, to: "/tmp/ainkrad-terminal-header-\(width).png")
    }

    @Test func theListHeadingAndTheEmptyStateFollowTheMockup() async throws {
        for (name, terminals) in [("list", [terminal("a", age: 30)]), ("empty", [])] {
            let (model, scratch) = model(terminals: terminals)
            let shell = ShellModel(defaults: scratch.defaults)
            @FocusState var find: Bool
            let size = CGSize(width: 1200, height: 520)
            let view = NSHostingView(
                rootView: TerminalListView(width: .wide, findFocused: $find)
                    .padding(Space.s3).frame(width: size.width, height: size.height)
                    .background(Color(white: 0.12)).environment(model).environment(shell).coreTheme())
            try render(view, size: size, to: "/tmp/ainkrad-terminals-round2-\(name).png")
        }
    }

    private func render(_ view: NSView, size: CGSize, to path: String) throws {
        view.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        defer { window.close() }
        RunLoop.main.run(until: .now + 1)
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

/// A screen that records its layout modes and answers nothing.
@MainActor
private final class StubEngine: TerminalEngine {
    let view = NSView()
    var onInput: ((Data, Bool) -> Void)?
    var onFit: ((Int, Int) -> Void)?
    var onBell: (() -> Void)?
    var onEnd: (() -> Void)?
    var modes: [TerminalLayoutMode] = []
    var isLaidOut: Bool { true }
    var hasRealFrame: Bool { true }
    var size: (cols: Int, rows: Int) { (100, 30) }
    var isFocused: Bool { false }
    var fullScreenProgram: Bool { false }
    func apply(_ style: TerminalStyle) {}
    func feed(_ data: Data, history: Bool) {}
    func reset() {}
    func layoutMode(_ mode: TerminalLayoutMode) { modes.append(mode) }
    func layoutNow() {}
    func focus() {}
}
