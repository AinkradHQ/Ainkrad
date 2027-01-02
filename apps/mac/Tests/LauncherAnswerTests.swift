import AinkradKit
import Foundation
import OpenAPIRuntime
import Testing

@testable import AinkradMac

/// The rule these hold: from the launcher, Return or a click answers only a request whose whole content was on screen,
/// the one shown, with the answer the row names.
@MainActor
struct LauncherAnswerTests: BrainFixtures {
    private static let both = [("yes", "allow_once"), ("no", "reject_once")]

    /// A session whose agent waits for permission: `call` is its ACP tool call, as Core passes it on.
    private func asking(
        _ id: String, _ title: String = "Lumen", call: String? = nil, options: [(String, String)] = both
    ) throws -> Session {
        let call = call ?? #"{"toolCallId":"t","title":"Terminal","kind":"execute","rawInput":{"command":"make"}}"#
        return Session(
            id: id, projectId: "p1", runnerId: "r", agent: "claude", title: title, state: .asking, branch: nil,
            branches: [], mode: nil,
            pendingAsk: .init(
                askId: "ask-\(id)",
                toolCall: try JSONDecoder().decode(OpenAPIObjectContainer.self, from: Data(call.utf8)),
                options: options.map { .init(optionId: $0.0, name: $0.0, kind: $0.1) }),
            usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: now,
            updatedAt: now)
    }

    /// The launcher's ranked rows for `query`, with these sessions waiting.
    private func rows(_ sessions: [Session], _ query: String) -> [LauncherRow] {
        let shell = ShellModel()
        let stores = CoreStores()
        for session in sessions { stores.sessions.upsert(session) }
        shell.asks = sessions.map { ShellItem(id: $0.id, title: $0.title, detail: "", request: "ask-\($0.id)") }
        return Launcher.rank(Launcher.entries(shell, stores: stores, query: query), query: query)
    }

    private func answers(_ rows: [LauncherRow]) -> [LauncherEntry.Target] {
        rows.filter(\.entry.answers).map(\.entry.target)
    }

    private func answer(_ id: String, _ allow: Bool) -> LauncherEntry.Target {
        .action(.answer(id: id, ask: "ask-\(id)", allow: allow))
    }

    @Test func eachAnswerIsOfferedOnlyForItsOwnVerbs() throws {
        let uploads = try asking("a", "Deny list for uploads")
        #expect(answers(rows([uploads], "deny once")) == [answer("a", false)])
        #expect(answers(rows([try asking("a", "API port")], "approve api")) == [answer("a", true)])
        let name = "Fix the new API port and all the tests"
        for query in ["", "a", "all", "api", "the", "port", "new", "fix", "allo", "allow monorepo", "once"] {
            #expect(!Launcher.asks(query, for: name, allow: true), "\(query)")
            #expect(!Launcher.asks(query, for: name, allow: false), "\(query)")
        }
        #expect(Launcher.asks(name.lowercased(), for: name, allow: true))
        #expect(Launcher.asks("allow port", for: name, allow: true))
        #expect(!Launcher.asks("allow port", for: name, allow: false))
    }

    @Test func anAnswerRowIsNeverSelectedForYou() throws {
        let two = [try asking("a", "Allow list for uploads"), try asking("b")]
        for query in ["allow", "allow list for uploads", "deny"] {
            let found = rows(two, query)
            let at = try #require(Launcher.selection(found, picked: nil))
            #expect(at == 0 && !found[at].entry.answers, "\(query)")
        }
        #expect(answers(rows(two, "allow")) == [answer("a", true), answer("b", true)])
        // A picked row that left the list falls back to one that answers nothing.
        let found = rows(two, "allow")
        #expect(Launcher.selection(found, picked: "do.allow.gone") == 0)
    }

    @Test func hoverAndClickCannotAnswerUnread() throws {
        let found = rows([try asking("a")], "allow")
        let allow = try #require(found.first(where: \.entry.answers)?.entry)
        #expect(Launcher.hover(allow, picked: "lore.search") == "lore.search")
        #expect(Launcher.press(allow, selected: false, shownWhole: true, pickedFor: 9) == .select)
        #expect(Launcher.press(allow, selected: true, shownWhole: true, pickedFor: 0.2) == .ignore)
        #expect(Launcher.press(allow, selected: true, shownWhole: true, pickedFor: 0.6) == .run)
        #expect(Launcher.press(allow, selected: true, shownWhole: false, pickedFor: 9) == .open(session: "a"))
        let other = try #require(found.first { !$0.entry.answers }?.entry)
        #expect(Launcher.hover(other, picked: nil) == other.id)
        #expect(Launcher.press(other, selected: false, shownWhole: false, pickedFor: 0) == .run)
    }

    /// At the shell's lowest window a box under a long list ends below the window: that command wasn't read.
    @Test func aCommandBoxCutOffByTheWindowCannotBeAnswered() throws {
        let allow = try #require(rows([try asking("a")], "allow").first(where: \.entry.answers)?.entry)
        let room = 640 * (1 - Launcher.topInset)
        #expect(Launcher.shownWhole(text: 40, box: 160, bottom: room, room: room))
        let cut = Launcher.shownWhole(text: 40, box: 160, bottom: room + 1, room: room)
        #expect(!cut)
        #expect(Launcher.press(allow, selected: true, shownWhole: cut, pickedFor: 9) == .open(session: "a"))
        #expect(!Launcher.shownWhole(text: 161, box: 160, bottom: 300, room: room))
    }

    /// What the bell and the launcher answer in place: a permission, with all of what it would do.
    @Test func onlyWhatCanBeShownWholeIsAnsweredInPlace() throws {
        let long = "cd packages/app && pnpm install --frozen-lockfile && pnpm test --filter onboarding"
        let run = try asking(
            "a", call: #"{"toolCallId":"t","title":"Terminal","kind":"execute","rawInput":{"command":"\#(long)"}}"#)
        #expect(run.answersInPlace)
        #expect(run.askInFull == "Wants to run \(long)" && run.askOnTheBell == run.askInFull)
        let endless = String(repeating: "make test && ", count: 40)
        let tooLong = try asking(
            "a", call: #"{"toolCallId":"t","title":"Terminal","kind":"execute","rawInput":{"command":"\#(endless)"}}"#)
        #expect(tooLong.answersInPlace && tooLong.askOnTheBell == nil, "the bell opens what it can't show whole")
        let fetch = try asking(
            "a",
            call:
                #"{"toolCallId":"t","title":"Fetch docs","kind":"fetch","rawInput":{"url":"https://example.com/a"}}"#)
        #expect(fetch.askInFull == "Wants to read a web page: https://example.com/a")
        // Codex names a folder with every command, and Claude Code a `prompt` with every fetch.
        let inAFolder = try asking(
            "a", call: #"{"toolCallId":"t","kind":"execute","rawInput":{"command":"make","cwd":"/work/app"}}"#)
        #expect(inAFolder.answersInPlace && inAFolder.askInFull == "Wants to run make in /work/app")
        let asked = #""url":"https://example.com/a","prompt":"Summarize it""#
        #expect(try asking("a", call: #"{"toolCallId":"t","kind":"fetch","rawInput":{\#(asked)}}"#).answersInPlace)
        let tall = String(repeating: #"make\n"#, count: 12) + "make"
        let thirteen = try asking(
            "a", call: #"{"toolCallId":"t","title":"Terminal","kind":"execute","rawInput":{"command":"\#(tall)"}}"#)
        #expect(thirteen.answersInPlace && thirteen.askOnTheBell == nil, "the bell opens a tall command")
        for call in [
            #"{"toolCallId":"t","title":"npm test","kind":"execute"}"#,
            #"{"toolCallId":"t","title":"Fetch https://example.com/a","kind":"fetch"}"#,
            #"{"toolCallId":"t","title":"Edit src/a.ts","kind":"edit"}"#,
            #"{"toolCallId":"t","title":"Deploy","kind":"other"}"#,
            #"{"toolCallId":"t","kind":"switch_mode"}"#,
        ] {
            #expect(!(try asking("a", call: call)).answersInPlace, "\(call)")
        }
        var stopped = run
        stopped.state = .interrupted
        #expect(!stopped.answersInPlace)
    }

    @Test func aRequestWithMoreThanItsCommandIsOpenedNotAnswered() throws {
        for extra in [#""host":"prod""#, #""dangerouslyDisableSandbox":true"#, #""run_in_background":true"#] {
            let call = #"{"toolCallId":"t","kind":"execute","rawInput":{"command":"systemctl stop db",\#(extra)}}"#
            let session = try asking("a", call: call)
            #expect(session.askInFull == nil && !session.answersInPlace, "\(extra)")
        }
        let quiet = #""command":"make","description":"Build","timeout":5,"run_in_background":false"#
        #expect(try asking("a", call: #"{"toolCallId":"t","kind":"execute","rawInput":{\#(quiet)}}"#).answersInPlace)
    }

    @Test func allowIsNeverAnAlwaysAndDenyIsNeverAnApproval() throws {
        let never = try asking("a", options: [("never", "reject_always"), ("yes", "allow_once")])
        #expect(never.answerOption(allow: false) == "never")
        #expect(never.answerOption(allow: true) == "yes")
        let once = try asking(
            "a", options: [("never", "reject_always"), ("always", "allow_always"), ("no", "reject_once")])
        #expect(once.answerOption(allow: false) == "no")
        #expect(once.answerOption(allow: true) == nil)
        #expect(!once.answersInPlace)
        #expect(try asking("a", options: [("yes", "allow_once")]).answerOption(allow: false) == nil)
    }

    @Test func anAnswerToAnotherRequestIsRefused() async throws {
        let scratch = Scratch()
        let stores = CoreStores()
        stores.sessions.upsert(try asking("a", options: [("always", "allow_always"), ("no", "reject_once")]))
        let model = SessionsModel(stores: stores, defaults: scratch.defaults, remembers: false) { nil }
        let changed = await model.answerFromBell("a", allow: false, ask: "ask-old")
        #expect(changed == "It asks something else now. Open the AI Session to read it.")
        let always = await model.answerFromBell("a", allow: true, ask: "ask-a")
        #expect(always == "It offers no “Allow once”. Open the AI Session to answer it.")
        // The right request and an option it offers: only the missing Core stops it.
        let deny = await model.answerFromBell("a", allow: false, ask: "ask-a")
        #expect(deny == "This Mac isn't connected to a Core yet.")
    }
}
