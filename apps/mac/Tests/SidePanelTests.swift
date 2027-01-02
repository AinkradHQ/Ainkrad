import AinkradKit
import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// The AI Session's side panel: how wide it is, what it opens on, and what becomes of the shell it started. Its
/// pictures (beside the conversation, and in its place) are written to the `AINKRAD_SHOTS` folder, night and day.
@MainActor
struct SidePanelTests: TerminalFixtures {
    @Test func itTakesNoMoreThanHalfAndTakesTheTilesPlaceUnder640() {
        #expect(SidePanelWidth.beside(tile: 1400, wanted: 360) == 360)
        #expect(SidePanelWidth.beside(tile: 900, wanted: 640) == 450)
        #expect(SidePanelWidth.beside(tile: 640, wanted: 360) == 320)
        #expect(SidePanelWidth.beside(tile: 639, wanted: 360) == nil)
        #expect(SidePanelWidth.beside(tile: 470, wanted: 360) == nil)
        // Not measured yet.
        #expect(SidePanelWidth.beside(tile: 0, wanted: 360) == 360)
    }

    @Test func itOpensOnChangesOrOnThePlanThatWaits() throws {
        let model = try sessions()
        model.selection = "s1"
        model.togglePanel()
        #expect(model.panel == .changes)
        model.togglePanel()
        #expect(model.panel == nil)
        let ask =
            #"{"ask_id":"q1","tool_call":{"toolCallId":"t1","title":"Approve Plan","kind":"switch_mode","rawInput":{"plan":"1. Test it"}},"options":[{"option_id":"y","name":"Yes","kind":"allow_once"}]}"#
        model.stores.histories.load("s1", rows: [try row("ask", ask)])
        model.togglePanel()
        #expect(model.panel == .plan)
    }

    @Test func anotherAISessionNeverOpensOnTheTerminal() throws {
        let model = try sessions()
        model.selection = "s1"
        model.open(.terminal)
        model.selection = "s2"
        #expect(model.panel == .changes)
    }

    @Test func theListGivesWayBeforeThePanelAndAWiderWindowNeverShowsLess() {
        // 0: the panel in the conversation's place, 1: beside it, 2: beside it with the session list.
        func shows(_ window: CGFloat, listWanted: Bool) -> Int {
            let list = listWanted && window >= SidePanelWidth.listNeeds(panelOpen: true)
            let row = SidePanelWidth.row(window: window, panelOpen: true, listHidden: !listWanted)
            guard SidePanelWidth.beside(tile: row, wanted: 360) != nil else { return 0 }
            return list ? 2 : 1
        }
        let windows: [CGFloat] = [470, 640, 800, 900, 964, 1400]
        #expect(windows.map { shows($0, listWanted: true) } == [0, 0, 1, 1, 2, 2])
        #expect(windows.map { shows($0, listWanted: false) } == [0, 0, 1, 1, 1, 1])
    }

    @Test func aShellStartedByThePanelOpensAtItsSizeAndEndsWhenItsMachineSaysItIsIdle() async throws {
        let core = FakeCore([
            "/terminals": [.json(201, made("running"))],
            "/terminals/n/end-if-idle": [.json(200, made("ended"))], "/terminals/n": [.json(204, "")],
        ])
        let (model, scratch) = model(core: try connection(core), terminals: [])
        _ = scratch
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        #expect(model.panelOpeningSize == TerminalMetrics.panelSize, "not shown yet")
        model.panelWell = CGSize(width: 640, height: 700)
        #expect(model.panelOpeningSize != TerminalMetrics.panelSize)

        await model.openForPanel(session("s1"))
        #expect(model.shells.started == ["n"])

        model.closePanel()
        // Ended, then removed, so the panel starts a fresh one next time.
        try await until { toasts == ["Terminal ended with the side panel"] }
        #expect(await core.paths == ["/terminals", "/terminals/n/end-if-idle", "/terminals/n"])
        #expect(model.shells.started.isEmpty && !model.poppedOut.contains("n"))
    }

    /// Busy, no answer, or a Core that can't be asked: never removed.
    @Test func aShellNotSaidToHaveEndedMovesToTerminals() async throws {
        let replies: [FakeCore.Reply] = [.json(200, made("running")), .failure, .json(404, "{}")]
        for reply in replies {
            let core = FakeCore(["/terminals/a/end-if-idle": [reply]])
            let (model, scratch) = model(core: try connection(core))
            _ = scratch
            var toasts: [String] = []
            model.showToast = { toasts.append($0.message) }
            started(["a"], in: model)

            model.closePanel()

            try await until { !toasts.isEmpty }
            #expect(toasts == ["Its terminal may still be in use, so it moved to Terminals."])
            #expect(model.poppedOut == ["a"])
            #expect(await core.paths == ["/terminals/a/end-if-idle"])
        }
    }

    @Test func aShellOpenedInAnyTerminalsWindowIsThePersonsForGood() async throws {
        let core = FakeCore([:])
        let (panel, scratch) = model(core: try connection(core))
        let (window, other) = model(core: try connection(core))
        _ = (scratch, other)
        window.shells = panel.shells
        var toasts: [String] = []
        panel.showToast = { toasts.append($0.message) }
        started(["a", "b"], in: panel)

        window.open("a", fromList: false)
        #expect(panel.shows("a"), "so the panel leaves it to that window's size")
        window.open("c", fromList: false)
        panel.closePanel()

        // Only the other one is asked about.
        try await until { !toasts.isEmpty }
        #expect(await core.paths == ["/terminals/b/end-if-idle"])
        #expect(panel.poppedOut == ["b"])
    }

    @Test func aShellAnotherWindowsPanelHasIsLeftUntilThatOneCloses() async throws {
        let core = FakeCore([:])
        let (first, scratch) = model(core: try connection(core))
        let (second, other) = model(core: try connection(core))
        _ = (scratch, other)
        second.shells = first.shells
        var toasts: [String] = []
        first.showToast = { toasts.append($0.message) }
        second.showToast = { toasts.append($0.message) }
        started(["a", "b"], in: first)
        second.shells.hold("a", by: second)

        first.closePanel()
        try await until { toasts.count == 1 }
        #expect(await core.paths == ["/terminals/b/end-if-idle"])

        second.closePanel()
        try await until { toasts.count == 2 }
        #expect(await core.paths == ["/terminals/b/end-if-idle", "/terminals/a/end-if-idle"])
    }

    @Test func aShellThatArrivesAfterThePanelClosedEndsAtOnce() async throws {
        let core = FakeCore([
            "/terminals": [.json(201, made("running"))],
            "/terminals/n/end-if-idle": [.json(200, made("ended"))], "/terminals/n": [.json(204, "")],
        ])
        let (model, scratch) = model(core: try connection(core), terminals: [])
        _ = scratch
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }

        let opening = Task { await model.openForPanel(session("s1")) }
        try await until { !model.makingPanel.isEmpty || !model.shells.started.isEmpty }
        model.closePanel()
        await opening.value

        try await until { toasts == ["Terminal ended with the side panel"] }
        #expect(model.shells.started.isEmpty)
    }

    /// The panel's view, still leaving, asked for a shell once its idle one was ended and removed (2027-01-02 walk).
    @Test func aClosedPanelOpensNoShell() async throws {
        let core = FakeCore([:])
        let (model, scratch) = model(core: try connection(core), terminals: [])
        _ = scratch
        model.closePanel()
        await model.openForPanel(session("s1"))
        #expect(await core.paths.isEmpty)
    }

    @Test func closingThePanelIsDecidedByTheModelWithNothingOnScreen() throws {
        let model = try sessions()
        var open: [Bool] = []
        model.panelToggled = { open.append($0) }
        model.panel = .changes
        model.panel = .terminal
        model.panel = nil
        #expect(open == [true, false])
    }

    private func started(_ ids: [String], in panel: TerminalsModel) {
        for id in ids {
            panel.shells.started.insert(id)
            panel.shells.hold(id, by: panel)
        }
    }

    private func made(_ state: String) -> String {
        #"{"id":"n","runner_id":"m1","folder":{"kind":"session","id":"s1"},"title":"n","state":"\#(state)","created_at":"2026-12-10T10:00:00Z","updated_at":"2026-12-10T10:00:00Z"}"#
    }

    // MARK: Pictures

    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]

    /// Beside the conversation in a wide tile, and in its place, with the way back, in a third of the screen.
    @Test(.enabled(if: folder != nil)) func thePanelDrawsBesideAndInPlace() async throws {
        let diff =
            #"{"files":[{"path":"src/auth/login.ts","status":"modified","patch":"@@ -1 +1 @@\n-secure: false\n+secure: true\n"}]}"#
        for night in [true, false] {
            for (name, width) in [("side-panel-beside", CGFloat(1400)), ("side-panel-place", 470)] {
                let model = try sessions(FakeCore(["/sessions/s1/diff": [.json(200, diff)]]))
                model.selection = "s1"
                model.open(.changes)
                try await draw(model, name, width: width, night: night)
            }
        }
    }

    private func draw(_ model: SessionsModel, _ name: String, width: CGFloat, night: Bool) async throws {
        // Over the wallpaper, as in the app: glass over nothing draws as a blank slab.
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            SessionDetail(window: width)
        }
        .environment(model)
        .environment(ProjectsModel(stores: CoreStores()) { nil })
        .environment(BrainModel(stores: CoreStores()) { nil })
        .environment(ShellModel(defaults: Scratch().defaults))
        .coreTheme()
        .frame(width: width, height: 700)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 700), styleMask: [.borderless],
            backing: .buffered, defer: false)
        // Closed by the test, released by Swift: AppKit must not release it too.
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(800))
        guard let folder = Self.folder, let png = try await WindowShot.png(host) else { return }
        try png.write(
            to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(Int(width))-\(night ? "night" : "day").png"))
    }

    // MARK: Made-up data

    private func connection(_ core: FakeCore) throws -> CoreConnection {
        CoreConnection(endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
    }

    private func session(_ id: String) -> Session {
        Session(
            id: id, projectId: "p", runnerId: "m1", agent: "claude", title: "Secure the login cookie",
            state: .waiting, branch: "fix/login-cookie", branches: [], mode: nil, pendingAsk: nil,
            usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: now,
            updatedAt: now)
    }

    private func sessions(_ core: FakeCore? = nil) throws -> SessionsModel {
        let connection = try core.map { try self.connection($0) }
        let stores = CoreStores()
        stores.sessions.load([session("s1"), session("s2")])
        let report = "Fixed: the cookie is now secure, and the sign-in tests pass."
        let data = #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"\#(report)"}}"#
        stores.histories.load("s1", rows: [try row("acp", data)])
        return SessionsModel(stores: stores, defaults: Scratch().defaults, remembers: false) { connection }
    }

    private func row(_ kind: String, _ data: String) throws -> SessionUpdateRow {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let row = #"{"seq":1,"at":"2027-01-01T00:00:00Z","kind":"\#(kind)","data":\#(data)}"#
        return try decoder.decode(SessionUpdateRow.self, from: Data(row.utf8))
    }
}
