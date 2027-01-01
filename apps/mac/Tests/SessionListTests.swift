import AinkradKit
import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

@testable import AinkradMac

/// The AI Sessions list: what needs you first, then each project under Today, This week and Earlier; search and the
/// project filter narrow it.
struct SessionListTests {
    /// Thursday 11 December 2026, 15:00 in UTC.
    private let now = Date(timeIntervalSince1970: 1_797_087_600)
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let projects = [project("p1", "Orbit"), project("p2", "Nimbus")]

    @Test func aSessionThatWorksLongOrOnAMachineShortOfMemoryNeedsALook() {
        var long = session("long", "p1", .working)
        long.workingSince = now.addingTimeInterval(-45 * 60)
        var fresh = session("fresh", "p1", .working)
        fresh.workingSince = now.addingTimeInterval(-5 * 60)
        var machine = Runner(id: "r", name: "lab", platform: "macos-arm64", online: true, agents: [])
        #expect(SessionGuard.note(long, on: machine, now: now) == "It has worked for 45 min without a pause.")
        #expect(SessionGuard.note(fresh, on: machine, now: now) == nil)

        machine.freeMemoryMb = 614
        machine.lowMemory = true
        #expect(SessionGuard.note(fresh, on: machine, now: now) == "lab is low on memory: 0.6 GB free.")
        // Only a working session: one that waits for you uses nothing.
        #expect(SessionGuard.note(session("idle", "p1", .waiting), on: machine, now: now) == nil)

        // It joins "Needs you", though it asks nothing.
        let list = SessionList(
            sessions: [fresh, long], projects: [project("p1", "Lanterna")], needing: ["long"], now: now)
        #expect(list.groups.map(\.kind) == [.needsYou, .project])
        #expect(list.groups[0].buckets.flatMap(\.sessions).map(\.id) == ["long"])
        #expect(list.groups[1].buckets.flatMap(\.sessions).map(\.id) == ["fresh"])
    }

    @Test func oneStateModelSaysWhereASessionStands() {
        func stopped(_ kind: Components.Schemas.Session.NeedsPayload.KindPayload?, _ text: String = "") -> Session {
            var stopped = session("w", "p1", .waiting)
            stopped.needs = kind.map { .init(kind: $0, text: text) }
            return stopped
        }
        #expect(session("a", "p1", .working).phase == .working)
        #expect(session("a", "p1", .starting).phaseLabel == "Starting")
        // Nothing runs and nothing is open: only then is it ready, and it needs nobody.
        #expect(stopped(nil).phase == .ready && !stopped(nil).needsYou)
        // It stopped short: the row says which way, and why.
        #expect(
            stopped(.question, "Skip the flaky test, or fix it?").needLine == "Asks: Skip the flaky test, or fix it?")
        let limit = stopped(.blocked, "Its account is at its usage limit. Send your message again on another account.")
        #expect(limit.phase == .blocked && limit.needsYou)
        let raw = "agent executor error: model crashed at step 4: 0x7f"
        #expect(stopped(.failed, raw).needLine == "Failed: It stopped with an error.")
        #expect(session("a", "p1", .interrupted).needLine == "Blocked: The machine restarted. Send a message to go on.")
        #expect(session("a", "p1", .failed).phase == .failed)
        var away = session("a", "p1", .failed)
        away.archived = true
        #expect(!away.needsYou)

        // One "Needs you" group holds all three.
        let list = SessionList(
            sessions: [limit, session("f", "p1", .failed), session("r", "p2", .waiting)], projects: projects, now: now,
            calendar: calendar)
        #expect(list.groups.map(\.title) == ["Needs you", "Nimbus"])
        #expect(list.groups[0].buckets.flatMap(\.sessions).map(\.id) == ["w", "f"])

        // The thread's last note says it in two lines: what, then what to do.
        let note = ThreadBlock.Note(kind: .caution, text: "It stopped with an error.")
        let words = ThreadNoteView.words(note, need: limit.need)
        #expect(words.title == "Blocked: Its account is at its usage limit.")
        #expect(words.text == "Send your message again on another account.")
        #expect(ThreadNoteView.words(note, need: nil).title == "It stopped with an error.")
    }

    @Test func needsYouComesFirstThenEachProjectInItsOrder() {
        let list = SessionList(
            sessions: [
                session("a", "p2", .working, minutesAgo: 1),
                session("b", "p1", .asking, minutesAgo: 2),
                session("c", "p1", .ended, minutesAgo: 3),
            ], projects: projects, now: now, calendar: calendar)
        #expect(list.groups.map(\.title) == ["Needs you", "Orbit", "Nimbus"])
        #expect(list.groups[0].buckets.flatMap(\.sessions).map(\.id) == ["b"])
        #expect(list.order.map(\.id) == ["b", "c", "a"])
        #expect(list.groups[2].working == 1)
    }

    @Test func sessionsFallIntoTodayThisWeekAndEarlier() {
        let list = SessionList(
            sessions: [
                session("today", "p1", .ended, minutesAgo: 60),
                session("week", "p1", .ended, minutesAgo: 60 * 24 * 3),
                session("old", "p1", .ended, minutesAgo: 60 * 24 * 30),
            ], projects: projects, now: now, calendar: calendar)
        let buckets = list.groups[0].buckets
        #expect(buckets.map(\.age) == [.today, .week, .earlier])
        #expect(buckets.map { $0.sessions.map(\.id) } == [["today"], ["week"], ["old"]])
    }

    @Test func searchMatchesEveryWordInTheTitleOrTheProject() {
        let sessions = [
            session("a", "p1", .ended, title: "Fix the login test"),
            session("b", "p2", .ended, title: "Fix the export"),
        ]
        let byTitle = SessionList(sessions: sessions, projects: projects, query: "fix LOGIN", now: now)
        #expect(byTitle.order.map(\.id) == ["a"])
        let byProject = SessionList(sessions: sessions, projects: projects, query: "nimbus fix", now: now)
        #expect(byProject.order.map(\.id) == ["b"])
        #expect(SessionList(sessions: sessions, projects: projects, query: "kubernetes", now: now).isEmpty)
    }

    @Test func theProjectFilterKeepsOneProjectIncludingWhatNeedsYou() {
        let list = SessionList(
            sessions: [session("a", "p1", .asking), session("b", "p2", .asking), session("c", "p2", .ended)],
            projects: projects, project: "p2", now: now)
        #expect(list.order.map(\.id) == ["b", "c"])
    }

    @Test func aSessionOfAnUnknownProjectStillShows() {
        let list = SessionList(sessions: [session("a", "gone", .ended)], projects: projects, now: now)
        #expect(list.groups.map(\.title) == ["Other project"])
    }

    @Test func agesAreShortAndCalendarAware() {
        func ago(_ minutes: Double) -> String {
            SessionRow.ago(now.addingTimeInterval(-minutes * 60), now: now, calendar: calendar)
        }
        #expect(ago(0.5) == "now")
        #expect(ago(4) == "4 min")
        #expect(ago(180) == "3 h")
        #expect(ago(60 * 20) == "Yesterday")
        #expect(ago(60 * 24 * 3) == "3 days")
    }

    @Test func theAskSaysWhatItWants() throws {
        #expect(try asking("edit", "Edit src/a.ts").askSummary == "Wants to edit src/a.ts")
        #expect(try asking("execute", "pnpm build").askSummary == "Wants to run pnpm build")
        #expect(try asking("fetch", "https://example.com").askSummary == "Wants to read a web page")
        #expect(session("a", "p1", .working).askSummary == nil)
    }

    @Test func onlyAFileChangeAskIsOneAnEditsModeAnswers() throws {
        #expect(try asking("edit", "Edit src/a.ts").asksToChangeFiles)
        #expect(try !asking("execute", "pnpm build").asksToChangeFiles)
        #expect(!session("a", "p1", .working).asksToChangeFiles)
        #expect(ModeKind("bypassPermissions") == .bypass && ModeKind("acceptEdits") == .edit)
        #expect(ModeKind("auto") == .auto && ModeKind("plan") == .plan && ModeKind("default") == .manual)
        // An agent without modes says whether it asks; nothing when its machine can't tell.
        #expect(ModeWords.asking(true)?.title == "Asks first" && ModeWords.asking(false)?.title == "Bypass")
        #expect(ModeWords.asking(nil) == nil)
    }

    @MainActor @Test func aDraftStartsWhereYouWorkedLastOnThatProjectsMachine() {
        let stores = CoreStores()
        stores.projects.load(projects)
        stores.runners.load([
            Runner(id: "r", name: "studio", platform: "macos", online: true, agents: [], version: nil, lastSeenAt: nil)
        ])
        stores.sessions.load([session("a", "p2", .ended)])
        var draft = SessionDraft()
        #expect(draft.project(in: stores)?.id == "p2")
        #expect(draft.runner(in: stores)?.id == "r")
        #expect(draft.agent(in: stores) == nil)
        draft.project = "p1"
        #expect(draft.project(in: stores)?.id == "p1")
    }

    @MainActor @Test func theComposerOffersTheUnionOfOnlineMachinesAgentsCoreCanUse() {
        let stores = CoreStores()
        let claude = Components.Schemas.AgentInfo(id: "claude", name: "Claude Code", ready: true, needsLogin: true)
        let codex = Components.Schemas.AgentInfo(id: "codex", name: "Codex", ready: true)
        func machine(_ id: String, online: Bool, _ agents: [Components.Schemas.AgentInfo]) -> Runner {
            Runner(id: id, name: id, platform: "macos", online: online, agents: agents, version: nil, lastSeenAt: nil)
        }
        stores.runners.load([
            machine("a", online: true, [claude, codex]), machine("b", online: true, [codex]),
            machine("c", online: false, [claude]),
        ])
        var draft = SessionDraft()
        // Claude needs an account Core doesn't hold: only Codex, once.
        #expect(draft.agents(in: stores).map(\.id) == ["codex"])
        stores.logins.load([
            Login(
                id: "l", agent: "claude", label: "me", priority: 1, state: .ready, limitedUntil: nil,
                kind: .subscription, version: 1, updatedAt: .now, updatedBy: "dev")
        ])
        #expect(draft.agents(in: stores).map(\.id) == ["claude", "codex"])
        // A pinned machine offers only its own.
        draft.runner = "b"
        #expect(draft.agents(in: stores).map(\.id) == ["codex"])
        #expect(!draft.noMachineOnline(in: stores))
        // Nothing online and nothing pinned: Core would refuse.
        stores.runners.load([machine("c", online: false, [claude])])
        draft.runner = ""
        #expect(draft.noMachineOnline(in: stores))
    }

    @MainActor @Test func coreGetsTheStartUnlessAMachineIsPicked() {
        let stores = CoreStores()
        let at = Date(timeIntervalSince1970: 0)
        stores.projects.load([
            Project(
                id: "p", name: "Orbit", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at)
        ])
        let claude = Components.Schemas.AgentInfo(
            id: "claude", name: "Claude Code", ready: true,
            modes: [.init(id: "default", name: "Manual"), .init(id: "plan", name: "Plan")],
            models: [.init(id: "sonnet", name: "Sonnet"), .init(id: "opus", name: "Opus")])
        stores.runners.load([
            Runner(
                id: "off", name: "studio", platform: "macos", online: false, agents: [], version: nil, lastSeenAt: nil),
            Runner(
                id: "on", name: "laptop", platform: "macos", online: true, agents: [claude], version: nil,
                lastSeenAt: nil),
        ])
        var draft = SessionDraft()
        #expect(draft.runner(in: stores)?.id == "on")
        // Nothing pinned: Core picks the machine.
        #expect(draft.pinned(in: stores) == nil)
        // The agent's own modes; a mode it lacks falls back to its own first.
        #expect(draft.modes(in: stores).map(\.name) == ["Manual", "Plan"])
        draft.mode = "acceptEdits"
        #expect(draft.startMode(in: stores) == nil)
        draft.mode = "plan"
        #expect(draft.startMode(in: stores) == "plan")
        // Models work the same way.
        draft.model = "gpt-5"
        #expect(draft.startModel(in: stores) == nil)
        draft.model = "opus"
        #expect(draft.startModel(in: stores) == "opus")
        // No count until the machine says how many it runs.
        #expect(stores.slots(of: [stores.runners["on"]!]) == nil)
        let roomy = Runner(
            id: "x", name: "box", platform: "linux", online: true, agents: [], version: nil, lastSeenAt: nil, slots: 3)
        #expect(stores.slots(of: [roomy]) == "3 of 3 free")
        // Ready sessions give their slot up, so only running ones count.
        let busy = Runner(
            id: "r", name: "box", platform: "linux", online: true, agents: [], version: nil, lastSeenAt: nil, slots: 2)
        stores.sessions.load([session("w", "p1", .working), session("q", "p1", .waiting), session("a", "p1", .asking)])
        #expect(stores.slots(of: [busy]) == "all 2 busy, it waits")
        stores.sessions.load([session("w", "p1", .working), session("q", "p1", .waiting)])
        #expect(stores.slots(of: [busy]) == "1 of 2 free")
        // "Any machine" counts over all of them.
        #expect(stores.slots(of: [busy, roomy]) == "4 of 5 free")
        // Picking the offline machine on purpose keeps it.
        draft.runner = "off"
        #expect(draft.runner(in: stores)?.id == "off" && draft.pinned(in: stores)?.id == "off")
        // Any machine sets Settings' machine aside too.
        draft.preset.machine = "on"
        draft.runner = ""
        #expect(draft.pinned(in: stores) == nil)
    }

    @MainActor @Test func aMessageWrittenWhileItWorksIsQueuedAndCanBeTakenBack() async {
        let stores = CoreStores()
        stores.sessions.load([session("a", "p1", .working)])
        let model = SessionsModel(stores: stores) { nil }
        model.selection = "a"
        model.reply = "Also add tests"
        await model.sendReply()
        #expect(model.reply.isEmpty)
        #expect(model.waiting("a").map(\.text) == ["Also add tests"])
        #expect(model.waiting("a").first?.queued == true)
        model.unqueue(model.waiting("a")[0], from: "a")
        #expect(model.waiting("a").isEmpty)
        #expect(model.reply == "Also add tests")
    }

    @MainActor @Test func wordsSentWhileAPlanWaitsSendThePlanBack() async throws {
        let core = GatedCore()
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        var asking = session("a", "p1", .asking)
        let plan = try OpenAPIObjectContainer(unvalidatedValue: ["kind": "switch_mode", "title": "Ready to code?"])
        asking.pendingAsk = .init(
            askId: "ask-1", toolCall: plan,
            options: [
                .init(optionId: "go", name: "Yes, and edit", kind: "allow_once"),
                .init(optionId: "plan", name: "No, keep planning", kind: "reject_once"),
            ])
        let stores = CoreStores()
        stores.sessions.load([asking])
        let model = SessionsModel(stores: stores) { connection }
        model.selection = "a"
        model.reply = "Drop fix 3"
        let sent = Task { await model.sendReply() }
        // The plan goes back with "keep planning"; the words wait for the turn that ends with it.
        try await until { await core.holds("/answer") }
        let answer = try #require(await core.sent("/answer"))
        #expect(String(decoding: answer, as: UTF8.self).contains("\"plan\""))
        #expect(model.waiting("a").map(\.queued) == [true])
        await core.release("/answer")
        await sent.value
        // A command waiting for a yes is not answered by words: they only queue.
        var command = session("c", "p1", .asking)
        command.pendingAsk = .init(
            askId: "ask-2", toolCall: try OpenAPIObjectContainer(unvalidatedValue: ["kind": "execute"]),
            options: [.init(optionId: "no", name: "Deny", kind: "reject_once")])
        #expect(command.planToSendBack == nil)
    }

    @MainActor @Test func aQueuedMessageGoingOutNeverLeavesTheBoxBusy() async throws {
        let core = GatedCore()
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        let stores = CoreStores()
        stores.sessions.load([session("a", "p1", .working, minutesAgo: 2)])
        let scratch = Scratch()
        let model = SessionsModel(stores: stores, defaults: scratch.defaults, remembers: false) { connection }
        model.selection = "a"
        model.reply = "Also add tests"
        await model.sendReply()
        // A mode change is on its way when the session becomes ready and its queued message goes out.
        let mode = Task { await model.setMode("plan") }
        try await until { await core.holds("/mode") }
        #expect(model.sending)
        stores.sessions.upsert(session("a", "p1", .waiting, minutesAgo: 1))
        try await until { await core.holds("/prompt") }
        // The mode change finishes first, then the queued message.
        await core.release("/mode")
        await mode.value
        #expect(scratch.defaults.string(forKey: Prefs.agentMode("claude").key) == nil, "the pick stays in its session")
        await core.release("/prompt")
        try await until { model.pending["a"]?.map(\.queued) == [false] }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!model.sending)
    }

    @Test func machineErrorsReadAsPlainSentences() {
        #expect(PlainError.sentence("Not logged in.").hasPrefix("The agent isn't signed in"))
        #expect(
            PlainError.sentence("git worktree add failed: fatal: x")
                == "The machine couldn't make a working copy of the project.")
        #expect(PlainError.sentence("Out of credits") == "Out of credits")
        // An empty repo's error reads as it is and names the repo, so the notice can offer its first commit.
        let empty = "example/demo-web has no commits yet. Create its first commit, then try again."
        #expect(PlainError.sentence(empty) == empty)
        #expect(PlainError.emptyRepo(empty) == "example/demo-web")
        #expect(PlainError.emptyRepo("Out of credits") == nil)
        let git = "git fetch failed: fatal: Authentication failed for 'https://github.com/river/demo.git/'"
        #expect(PlainError.sentence(git) == "The machine couldn't sign in to the repository.")
        #expect(
            PlainError.sentence("Authentication error: User not found.").hasPrefix("The agent's account was refused"))
        #expect(PlainError.sentence("thread 'main' panicked at src/x.rs:1: boom") == "It stopped with an error.")
        #expect(PlainError.sentence(nil) == "It stopped with an error.")
    }

    @MainActor @Test func archivedSessionsLeaveTheListButFindStillFindsThem() {
        let stores = CoreStores()
        stores.projects.load(projects)
        var archived = session("b", "p1", .ended, title: "Old login work")
        archived.archived = true
        stores.sessions.load([session("a", "p1", .ended, title: "New work"), archived])
        let model = SessionsModel(stores: stores) { nil }
        #expect(model.list(at: now).order.map(\.id) == ["a"])
        model.query = "login"
        #expect(model.list(at: now).order.map(\.id) == ["b"])
        // Deleted here, it stays gone until an event newer than the delete brings it back.
        stores.sessions.remove("a", at: now)
        stores.sessions.upsert(session("a", "p1", .ended, title: "New work", minutesAgo: 5))
        #expect(stores.sessions["a"] == nil)
    }

    @MainActor @Test func newAISessionOpensTheStartScreenOncePerRequest() {
        let model = SessionsModel(stores: CoreStores()) { nil }
        model.selection = "a"
        model.answerNewSession(1)
        #expect(model.selection == nil)
        model.selection = "a"
        model.answerNewSession(1)
        #expect(model.selection == "a")
    }

    // MARK: Helpers

    @MainActor @Test func eachBranchHasItsOwnPullRequestAndANameIsSuggested() {
        var session = session("a", "p1", .waiting, title: "Greet.py wave function, café")
        session.branches = [
            .init(name: "feat/wave", prUrl: "https://github.com/o/r/pull/2"), .init(name: "fix/readme", prUrl: nil),
        ]
        #expect(session.pullRequest("feat/wave")?.absoluteString == "https://github.com/o/r/pull/2")
        #expect(session.pullRequest("fix/readme") == nil)
        #expect(session.pullRequest(nil) == nil)
        #expect(session.suggestedBranch == "feat/greet-py-wave-function-caf")
        session.title = "README.md sandbox line append"
        #expect(session.suggestedBranch == "docs/readme-md-sandbox-line-append")
        session.title = "Fix the login redirect"
        #expect(session.suggestedBranch == "fix/fix-the-login-redirect")
    }

    @MainActor @Test func aSessionAcrossReposHasABranchAndPullRequestPerRepo() {
        var session = session("a", "p1", .waiting)
        session.branches = [
            .init(repo: "api", name: "feat/one", prUrl: nil),
            .init(repo: "web", name: "feat/one", prUrl: "https://x/pull/1"),
            .init(repo: "api", name: "feat/two", prUrl: nil),
        ]
        #expect(session.spansRepos)
        #expect(session.repoHeads.map { "\($0.repo ?? "")/\($0.name)" } == ["api/feat/two", "web/feat/one"])
        #expect(session.pullRequest("feat/one", in: "web")?.absoluteString == "https://x/pull/1")
        #expect(session.pullRequest("feat/one", in: "api") == nil)
        session.branches = [.init(repo: "api", name: "feat/one", prUrl: nil)]
        #expect(!session.spansRepos && session.repoHeads.isEmpty)
    }

    @MainActor @Test func theBranchLineNamesTheBranchItsWorkGrewFrom() {
        var session = session("a", "p1", .waiting)
        session.branch = "fix/ci"
        session.branches = [.init(name: "fix/ci")]
        #expect(BranchLine(session: session, base: "main").title == "fix/ci → main")
        // The agent cut it from a pull request's branch, not from the project's base: that is where it lands.
        session.branches = [.init(name: "fix/ci", base: "chore/import")]
        #expect(BranchLine(session: session, base: "main").title == "fix/ci → chore/import")
    }

    @Test func changesGroupByRepoOnlyAcrossRepos() {
        let api = Changes.File(path: "README.md", status: "modified", patch: "", repo: "api")
        let web = Changes.File(path: "README.md", status: "modified", patch: "", repo: "web")
        let groups = Changes.byRepo([api, web])
        #expect(groups.map(\.repo) == ["api", "web"])
        #expect(api.id != web.id)
        let one = Changes.byRepo([api])
        #expect(one.count == 1 && one[0].repo == nil)
    }

    private func until(_ done: @MainActor () async -> Bool) async throws {
        for _ in 0..<300 where !(await done()) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await done())
    }

    private func asking(_ kind: String, _ title: String) throws -> Session {
        var session = session("a", "p1", .asking)
        let call = try OpenAPIObjectContainer(unvalidatedValue: ["kind": kind, "title": title])
        session.pendingAsk = .init(askId: "ask", toolCall: call, options: [])
        return session
    }

    private func session(
        _ id: String, _ project: String, _ state: Components.Schemas.SessionState, title: String = "Task",
        minutesAgo: Double = 1
    ) -> Session {
        let at = now.addingTimeInterval(-minutesAgo * 60)
        return Session(
            id: id, projectId: project, runnerId: "r", agent: "claude", title: title, state: state, branch: "b",
            branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil,
            archived: false, createdAt: at, updatedAt: at)
    }
}

private func project(_ id: String, _ name: String) -> Project {
    let at = Date(timeIntervalSince1970: 0)
    return Project(id: id, name: name, repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at)
}

struct SessionLayoutTests {
    @MainActor @Test func theSidePanelNeverMakesTheWindowWiderThanItIs() {
        // Wide: the panel as wanted, beside the conversation.
        #expect(SessionDetail.panelFit(available: 1400, wanted: 360) == (360, false))
        // Tighter: narrower, still beside it.
        let tight = SessionDetail.panelFit(available: 860, wanted: 360)
        #expect(!tight.over && tight.width >= SessionDetail.panelMinimum && tight.width < 360)
        // A half-screen window: over the conversation, inside the window.
        let narrow = SessionDetail.panelFit(available: 560, wanted: 600)
        #expect(narrow.over && narrow.width <= 560)
        // Beside it, the conversation keeps the room its ask buttons and box menus need.
        #expect(SessionDetail.panelFit(available: 760, wanted: 360).over)
    }
}

/// A Core that holds each request until the test lets it through, then accepts it (202).
actor GatedCore: ClientTransport {
    private var held: [String: CheckedContinuation<Void, Never>] = [:]
    /// The body of the last request to each path.
    private var bodies: [String: Data] = [:]

    /// The body last sent to the path ending in `suffix`.
    func sent(_ suffix: String) -> Data? { bodies.first { $0.key.hasSuffix(suffix) }?.value }

    func holds(_ suffix: String) -> Bool { held.keys.contains { $0.hasSuffix(suffix) } }

    func release(_ suffix: String) {
        guard let path = held.keys.first(where: { $0.hasSuffix(suffix) }) else { return }
        held.removeValue(forKey: path)?.resume()
    }

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (
        HTTPResponse, HTTPBody?
    ) {
        let path = request.path ?? ""
        if let body { bodies[path] = try? await Data(collecting: body, upTo: 1 << 20) }
        await withCheckedContinuation { held[path] = $0 }
        return (HTTPResponse(status: .accepted), nil)
    }
}
