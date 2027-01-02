import AinkradKit
import AppKit
import Foundation
import OpenAPIRuntime
import SwiftTerm
import Testing

@testable import AinkradMac

/// What answers an open request, and what never does: typed words, a mode change, a pick made for another command.
@MainActor
struct SessionAnswerTests {
    private let now = Date(timeIntervalSince1970: 1_797_087_600)

    @Test func wordsNeverApproveAPlan() async throws {
        let core = GatedCore()
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        var asking = session("a", "p1", .asking)
        let plan = try OpenAPIObjectContainer(unvalidatedValue: ["kind": "switch_mode"])
        asking.pendingAsk = .init(
            askId: "ask-1", toolCall: plan,
            options: [
                .init(optionId: "go", name: "Yes", kind: "allow_once"),
                .init(optionId: "always", name: "Yes, and edit", kind: "allow_always"),
            ])
        let stores = CoreStores()
        stores.sessions.load([asking])
        let model = SessionsModel(stores: stores) { connection }
        model.selection = "a"
        model.reply = "Drop fix 3"
        await model.sendReply()
        #expect(!(await core.holds("/answer")))
        #expect(model.waiting("a").map(\.queued) == [true])
        // Of two refusals, the one that says it once.
        asking.pendingAsk?.options += [
            .init(optionId: "never", name: "Never", kind: "reject_always"),
            .init(optionId: "no", name: "No", kind: "reject_once"),
        ]
        #expect(asking.planToSendBack?.option == "no")
    }

    @Test(arguments: ["execute", "edit", "switch_mode"])
    func aModeChangeNeverAnswersAnOpenRequest(kind: String) async throws {
        let core = GatedCore()
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        var asking = session("a", "p1", .asking)
        asking.pendingAsk = .init(
            askId: "ask-1", toolCall: try OpenAPIObjectContainer(unvalidatedValue: ["kind": kind]),
            options: [.init(optionId: "go", name: "Yes", kind: "allow_once")])
        let stores = CoreStores()
        stores.sessions.load([asking])
        let model = SessionsModel(stores: stores, defaults: Scratch().defaults, remembers: false) { connection }
        model.selection = "a"
        let mode = Task { await model.setMode("bypassPermissions") }
        try await until { await core.holds("/mode") }
        await core.release("/mode")
        await mode.value
        #expect(await core.sent("/answer") == nil)
        #expect(model.answered.isEmpty)
    }

    @Test func whatIsRememberedAboutARequestIsItsSessionsOwn() throws {
        let model = SessionsModel(stores: CoreStores(), defaults: Scratch().defaults, remembers: false) { nil }
        model.selection = "a"
        model.sawPlanEnd(of: "ask-1")
        #expect(model.readPlans.contains(SessionsModel.askKey("a", "ask-1")))
        #expect(!model.readPlans.contains(SessionsModel.askKey("b", "ask-1")))
    }

    @Test func aTitleAloneNeverSaysWhatARequestDoes() throws {
        #expect(try !ask(#"{"toolCallId":"t","title":"Deploy","kind":"other"}"#).saysWhatItDoes)
        #expect(
            try !ask(#"{"toolCallId":"t","title":"Edit a.ts","kind":"edit","locations":[{"path":"a.ts"}]}"#)
                .saysWhatItDoes)
        #expect(try !ask(#"{"toolCallId":"t","kind":"switch_mode","rawInput":{"plan":" \n "}}"#).saysWhatItDoes)
        let tool = try ask(#"{"toolCallId":"t","title":"Deploy","kind":"other","rawInput":{"to":"prod","app":"web"}}"#)
        #expect(tool.saysWhatItDoes && tool.input == "{\n  \"app\" : \"web\",\n  \"to\" : \"prod\"\n}")
        let fetch = try ask(
            #"{"toolCallId":"t","title":"Fetch https://docs.example.com","kind":"fetch","rawInput":{"url":"https://other.example.com"}}"#
        )
        #expect(fetch.url == "https://other.example.com")
    }

    @Test func theCardKeepsTheArgumentsItShowsNowhereElse() throws {
        let edit = try ask(
            #"{"toolCallId":"t","kind":"edit","content":[{"type":"diff","path":"a.ts","oldText":"a","newText":"b"}],"rawInput":{"file_path":"a.ts","old_string":"a","new_string":"b","replace_all":true}}"#
        )
        #expect(edit.input == "{\n  \"replace_all\" : true\n}")
        let plan = try ask(#"{"toolCallId":"t","kind":"switch_mode","rawInput":{"plan":"Do it"}}"#)
        #expect(plan.input == nil && plan.saysWhatItDoes)
        let fetch = try ask(#"{"toolCallId":"t","kind":"fetch","rawInput":{"url":"https://example.com"}}"#)
        #expect(fetch.input == nil && fetch.saysWhatItDoes)
        // Without a command, `description` can be the question itself.
        let question = try ask(#"{"toolCallId":"t","kind":"other","rawInput":{"description":"Delete the branch?"}}"#)
        #expect(question.input == "{\n  \"description\" : \"Delete the branch?\"\n}")
        let quiet = try ask(
            #"{"toolCallId":"t","kind":"edit","content":[{"type":"diff","path":"a.ts","oldText":"a","newText":"b"}],"rawInput":{"file_path":"a.ts","replace_all":false}}"#
        )
        #expect(quiet.input == nil)
        let codex = try ask(#"{"toolCallId":"t","kind":"execute","rawInput":{"command":"make","cwd":"/work/app"}}"#)
        #expect(codex.input == nil && codex.folder == "/work/app")
    }

    @Test func aCursorInABoxOrATerminalIsTyping() {
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        for view in [NSTextView(), TerminalView(frame: .zero)] as [NSView] {
            window.contentView?.addSubview(view)
            #expect(window.makeFirstResponder(view) && window.isTyping)
        }
        window.makeFirstResponder(nil)
        #expect(!window.isTyping)
    }

    /// The request as the card gets it, from Core's row.
    private func ask(_ call: String) throws -> SessionTimeline.Ask {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let row =
            #"{"seq":1,"at":"2027-01-02T00:00:00Z","kind":"ask","data":{"ask_id":"q1","tool_call":\#(call),"options":[]}}"#
        let rows = [try decoder.decode(SessionUpdateRow.self, from: Data(row.utf8))]
        return try #require(SessionTimeline(rows: rows).openAsk)
    }

    @Test func thePickShowsOnlyBesideTheCommandItWasMadeFor() {
        let long = String(repeating: "a", count: 250)
        let decision = { (about: String?) in
            CoreDecision(
                id: "d", at: now, kind: DecisionWords.permission, subject: "a", level: .suggest, decider: "rules",
                candidates: [], pick: "wait", open: false, about: about)
        }
        let shows = { (command: String?, about: String?) in
            DecisionWords.pick(for: "a", command: command, in: [decision(about)]) != nil
        }
        #expect(shows("cargo test\r\necho done", "cargo test"))
        #expect(shows(long, String(long.prefix(200))))
        #expect(!shows("rm -rf build", "cargo test"))
        #expect(!shows(nil, "cargo test"))
        // A file change's decision names no command.
        #expect(shows(nil, nil))
        #expect(!shows("cargo test", nil))
    }

    private func until(_ done: @MainActor () async -> Bool) async throws {
        for _ in 0..<300 where !(await done()) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await done())
    }

    private func session(
        _ id: String, _ project: String, _ state: Components.Schemas.SessionState, minutesAgo: Double = 1
    ) -> Session {
        let at = now.addingTimeInterval(-minutesAgo * 60)
        return Session(
            id: id, projectId: project, runnerId: "r", agent: "claude", title: "Task", state: state, branch: "b",
            branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil,
            archived: false, createdAt: at, updatedAt: at)
    }
}
