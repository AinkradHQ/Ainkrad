import AinkradKit
import AinkradUI
import Foundation
import OpenAPIRuntime
import Testing

@testable import AinkradMac

/// The project page's actions: Pulse's done rows and their Undo, the quick answer and its keys, the words after deleting branches,
/// Continue from here's focus, the Settings section and GitHub's sign-in events.
@MainActor
struct ProjectActionsTests {
    private let at = Date(timeIntervalSince1970: 1_797_087_600)

    private func model() -> (ProjectsModel, Box) {
        let model = ProjectsModel(stores: CoreStores()) { nil }
        let box = Box()
        model.showToast = { box.toasts.append($0) }
        return (model, box)
    }

    final class Box { var toasts: [ToastItem] = [] }

    @Test func aDoneRowReplacesItsItemOnceAndSaysSoInAToast() {
        let (model, box) = model()
        model.pulseDone("stale", "Deleted 3 stale branches", undo: nil)
        model.pulseDone("stale", "Deleted 3 stale branches", undo: nil)
        #expect(model.page.done.map(\.id) == ["stale"])
        #expect(box.toasts.last?.message == "Deleted 3 stale branches")
        #expect(box.toasts.last?.action == nil)
    }

    @Test func undoTakesTheDoneRowAwaySoItsItemComesBack() {
        let (model, box) = model()
        model.pulseDone("pr:api#7", "Started a review of #7 in api", undo: .takeBack(session: "s9"), open: "s9")
        #expect(box.toasts.last?.action != nil)
        #expect(box.toasts.last?.secondary != nil)
        model.undoDone("pr:api#7")
        #expect(model.page.done.isEmpty)
    }

    /// Try Again starts the work once more and puts the failed session away: its card, with its own Try Again, would
    /// otherwise stay beside the retry, and the week would count both. Undo brings it back.
    @Test func tryAgainPutsTheFailedSessionAway() async throws {
        func json(_ id: String, _ state: String, archived: Bool) -> FakeCore.Reply {
            .json(
                id == "b" ? 201 : 200,
                #"{"id":"\#(id)","project_id":"p1","runner_id":"r","agent":"claude","title":"Fix login","state":"\#(state)","branch":null,"mode":null,"usage":{"input":0,"output":0},"prompt":"Fix the login","archived":\#(archived),"created_at":"2027-01-01T00:00:00Z","updated_at":"2027-01-01T00:00:00Z"}"#
            )
        }
        let core = FakeCore([
            "/sessions": [json("b", "starting", archived: false)], "/sessions/a": [json("a", "failed", archived: true)],
        ])
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        let model = ProjectsModel(stores: CoreStores()) { connection }
        model.showToast = { _ in }
        model.open = "p1"
        model.stores.sessions.load([
            Session(
                id: "a", projectId: "p1", runnerId: "r", agent: "claude", title: "Fix login", state: .failed,
                branch: nil, branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil),
                error: "It stopped.", prompt: "Fix the login", archived: false, createdAt: at, updatedAt: at)
        ])
        await model.tryAgain("a", item: "failed:a")
        #expect(model.stores.sessions["a"]?.archived == true)
        #expect(model.stores.sessions["b"]?.state == .starting)
        #expect(model.page.done.first?.undo == .takeBack(session: "b", restoring: "a"))
    }

    /// The retry runs even when the failed session can't be put away: its item still becomes a done row, with Undo, so
    /// nobody starts it a second time.
    @Test func tryAgainSaysDoneWhenTheFailedSessionCantBePutAway() async throws {
        let core = FakeCore([
            "/sessions": [
                .json(
                    201,
                    #"{"id":"b","project_id":"p1","runner_id":"r","agent":"claude","title":"Fix login","state":"starting","branch":null,"mode":null,"usage":{"input":0,"output":0},"archived":false,"created_at":"2027-01-01T00:00:00Z","updated_at":"2027-01-01T00:00:00Z"}"#
                )
            ],
            "/sessions/a": [.json(500, "{}")],
        ])
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        let model = ProjectsModel(stores: CoreStores()) { connection }
        let box = Box()
        model.showToast = { box.toasts.append($0) }
        model.open = "p1"
        model.stores.sessions.load([
            Session(
                id: "a", projectId: "p1", runnerId: "r", agent: "claude", title: "Fix login", state: .failed,
                branch: nil, branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil),
                error: "It stopped.", prompt: "Fix the login", archived: false, createdAt: at, updatedAt: at)
        ])
        await model.tryAgain("a", item: "failed:a")
        #expect(model.page.done.map(\.id) == ["failed:a"])
        #expect(model.page.done.first?.undo == .takeBack(session: "b"))
        #expect(box.toasts.last?.message.contains("The old AI Session wasn’t put away") == true)
    }

    @Test func theFirstCommitSaysWhetherItWasMade() async throws {
        let core = FakeCore(["/projects/p1/repos/r0/first-commit": [.json(204, ""), .json(500, "{}")]])
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        let model = ProjectsModel(stores: CoreStores()) { connection }
        let box = Box()
        model.showToast = { box.toasts.append($0) }
        let repo = Components.Schemas.ProjectRepo(
            id: "r0", name: "tiles", repoUrl: "https://github.com/example-org/tiles", defaultBranch: "main",
            position: 0)
        #expect(await model.createFirstCommit(in: repo, of: "p1"))
        #expect(box.toasts.first?.message.hasPrefix("tiles has its first commit") == true)
        #expect(await model.createFirstCommit(in: repo, of: "p1") == false)
        #expect(box.toasts.last?.kind == .error)
    }

    /// The project page answers with Allow once or Deny only, under the whole command.
    @Test func theQuickAnswerNeverSendsAnAlwaysAndShowsTheWholeCommand() throws {
        let command = "make " + String(repeating: "release-", count: 20)
        let call = #"{"toolCallId":"t","title":"Terminal","kind":"execute","rawInput":{"command":"\#(command)"}}"#
        let session = try asking(
            call,
            options: [
                ("aa", "allow_always"), ("ao", "allow_once"), ("ra", "reject_always"), ("ro", "reject_once"),
            ])
        let quick = try #require(QuickAnswer(session))
        #expect(quick.choices.map(\.option) == ["ao", "ro"])
        #expect(quick.choices.map(\.name) == ["Allow once", "Deny"])
        #expect(quick.whole == "Wants to run \(command)")
    }

    @Test func aRequestThatCantBeAnsweredInPlaceHasNoQuickAnswer() throws {
        let edit = #"{"toolCallId":"t","title":"Edit a.ts","kind":"edit"}"#
        #expect(QuickAnswer(try asking(edit, options: [("ao", "allow_once"), ("ro", "reject_once")])) == nil)
        let run = #"{"toolCallId":"t","title":"Terminal","kind":"execute","rawInput":{"command":"make"}}"#
        #expect(QuickAnswer(try asking(run, options: [("aa", "allow_always"), ("ro", "reject_once")])) == nil)
    }

    @Test func aCommandTooLongForTheBellIsNotAnsweredOnThePageEither() throws {
        let command = String(repeating: "make test && ", count: 40)
        let call = #"{"toolCallId":"t","kind":"execute","rawInput":{"command":"\#(command)"}}"#
        #expect(QuickAnswer(try asking(call, options: [("ao", "allow_once"), ("ro", "reject_once")])) == nil)
    }

    @Test func aNumberKeyAnswersOnlyUncoveredAndSettledChoices() {
        let shown = Date.now
        let later = shown.addingTimeInterval(1)
        #expect(AnswerKeys.pressed("1", of: 2, takesKeys: true, shownAt: shown, now: later) == 0)
        #expect(AnswerKeys.pressed("1", of: 2, takesKeys: false, shownAt: shown, now: later) == nil)
        #expect(AnswerKeys.pressed("1", of: 2, takesKeys: true, shownAt: shown, now: shown) == nil)
    }

    /// Pulse's "Answer…" and its choices name the same request, so opening one shows the other.
    @Test func theToggleOpensTheChoicesItsPlaceAsksFor() {
        let waiting = session(branches: [])
        #expect(AnswerToggle(waiting, "pulse").key == AnswerToggle.key(waiting, "pulse"))
    }

    /// A session whose agent waits for permission: `call` is its ACP tool call.
    private func asking(_ call: String, options: [(String, String)]) throws -> Session {
        var waiting = session(branches: [])
        waiting.state = .asking
        waiting.pendingAsk = .init(
            askId: "ask", toolCall: try JSONDecoder().decode(OpenAPIObjectContainer.self, from: Data(call.utf8)),
            options: options.map { .init(optionId: $0.0, name: $0.0, kind: $0.1) })
        return waiting
    }

    /// What was picked beside the project's start box wins over Settings; the project is always the page's.
    @Test func thePicksBesideTheBoxStartTheSession() async throws {
        let core = FakeCore([
            "/sessions": [
                .json(
                    201,
                    #"{"id":"n","project_id":"p1","runner_id":"r2","agent":"codex","title":"Task","state":"starting","branch":null,"mode":null,"usage":{"input":0,"output":0},"archived":false,"created_at":"2027-01-01T00:00:00Z","updated_at":"2027-01-01T00:00:00Z"}"#
                )
            ]
        ])
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        let scratch = Scratch()
        scratch.defaults.set("claude", forKey: Prefs.agent.key)
        scratch.defaults.set("r1", forKey: Prefs.sessionMachine.key)
        let model = ProjectsModel(stores: CoreStores(), defaults: scratch.defaults) { connection }
        model.stores.runners.load(
            ["r1", "r2"].map { id in
                Runner(
                    id: id, name: id, platform: "x", online: true,
                    agents: [
                        .init(id: "claude", name: "Claude", ready: true),
                        .init(id: "codex", name: "Codex", ready: true),
                    ], version: nil, lastSeenAt: nil)
            })
        var picked = SessionDraft(preset: .stored(scratch.defaults))
        (picked.project, picked.agent, picked.runner, picked.mode) = ("elsewhere", "codex", "r2", "plan")
        let project = Project(id: "p1", name: "Atlas", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at)
        let session = await model.start("Task", focus: .project, in: project, picked: picked, toast: false)
        #expect(session?.id == "n")
        let data = try #require(await core.bodies["/sessions"])
        let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(body?["project_id"] as? String == "p1")
        #expect(body?["agent"] as? String == "codex")
        #expect(body?["runner_id"] as? String == "r2")
        #expect(body?["mode"] as? String == "plan")
    }

    @Test func aToastsUndoLeavesAnotherProjectsDoneRowAlone() {
        let (model, box) = model()
        model.open = "p1"
        model.pulseDone("stale", "Deleted 3 stale branches", undo: .restore([]))
        model.open = "p2"
        model.pulseDone("stale", "Deleted 2 stale branches", undo: .restore([]))
        guard case .undo(let undo) = box.toasts.first?.action else {
            Issue.record("the first toast offers no Undo")
            return
        }
        undo()
        #expect(model.page.done.map(\.text) == ["Deleted 2 stale branches"])
    }

    @Test func numberKeysPickNowsChoicesOnly() {
        #expect(AnswerKeys.label(0, numbered: true) == "1")
        #expect(AnswerKeys.label(0, numbered: false) == nil)
        #expect(AnswerKeys.label(9, numbered: true) == nil)
        #expect(AnswerKeys.choice("2", of: 2) == 1)
        #expect(AnswerKeys.choice("3", of: 2) == nil)
        #expect(AnswerKeys.choice("0", of: 2) == nil)
        #expect(AnswerKeys.choice("x", of: 2) == nil)
    }

    @Test func deletedBranchesAreNamedWhenOneElseCounted() {
        let one = [BranchName(repo: "api", name: "feat/old")]
        let three = ["a", "b", "c"].map { BranchName(repo: "web", name: $0) }
        #expect(ProjectsModel.deletedWords(one) == "Deleted feat/old in api")
        #expect(ProjectsModel.deletedWords(three) == "Deleted 3 branches")
    }

    @Test func continueFromHereFocusesTheSessionsBranchInItsRepo() {
        let made = session(branches: [
            .init(repo: "web", name: "perf/search", prUrl: "https://github.com/o/web/pull/88")
        ])
        #expect(TimelinePopover.focus(made) == StartFocus(repo: "web", branch: "perf/search"))
        #expect(TimelinePopover.pullRequestLinks(made).map(\.absoluteString) == ["https://github.com/o/web/pull/88"])
        #expect(TimelinePopover.focus(session(branches: [])) == .project)
    }

    @Test func aSessionSaysWhereItWorkedInAFewWords() {
        let both = session(branches: [.init(repo: "tiles", name: "a"), .init(repo: "web", name: "b")])
        #expect(both.reposWords(of: 2) == "all repos")
        #expect(both.reposWords(of: 3) == "tiles + web")
        #expect(session(branches: [.init(repo: "web", name: "b")]).reposWords(of: 1) == "web")
        #expect(session(branches: []).reposWords(of: 2) == nil)
    }

    @Test func settingsSitsAtTheRailsFootOnCommandFour() {
        #expect(ProjectSection.rail == [.overview, .sessions, .branches])
        #expect(ProjectSection.settings.key == "4")
        #expect(ProjectSection.badge(.settings, sessions: [], stale: 3) == nil)
    }

    @Test func gitHubsAnswerClosesOrExplainsTheSignIn() throws {
        let (model, _) = model()
        model.heard(try event("github.login_failed", #"{"reason":"The code expired."}"#))
        #expect(model.signIn == nil)  // nothing was asked
        model.signIn = .code("30B4-4D58", nil)
        model.heard(try event("github.login_failed", #"{"reason":"The code expired."}"#))
        #expect(model.signIn == .failed("The code expired."))
        model.signIn = .code("30B4-4D58", nil)
        model.heard(try event("github.logged_in", #"{"login":"octo"}"#))
        #expect(model.signIn == nil)
    }

    private func session(branches: [Components.Schemas.SessionBranch]) -> Session {
        Session(
            id: "s", projectId: "p1", runnerId: "r", agent: "claude", title: "Speed up search", state: .working,
            branch: branches.first?.name, branches: branches, mode: nil, pendingAsk: nil,
            usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: at, updatedAt: at)
    }

    private func event(_ kind: String, _ data: String) throws -> Event {
        let json = #"{"seq":1,"at":"2026-12-13T10:00:00Z","kind":"\#(kind)","subject":"github","data":\#(data)}"#
        return try Event(json: Data(json.utf8))
    }
}
