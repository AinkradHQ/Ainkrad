import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// The sheet a pull request opens from: it starts from the session's own words, and what the person leaves or
/// changes is what Core is sent.
@MainActor
struct PullRequestSheetTests {
    private func model(_ core: GatedCore, defaults: UserDefaults) throws -> SessionsModel {
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        let stores = CoreStores()
        let at = Date(timeIntervalSince1970: 1_797_087_600)
        stores.sessions.load([
            Session(
                id: "a", projectId: "p1", runnerId: "r", agent: "claude", title: "Fix the login redirect",
                state: .waiting, branch: "fix/login",
                branches: [.init(repo: nil, name: "fix/login", prUrl: nil, base: "release/2")], mode: nil,
                pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false,
                createdAt: at, updatedAt: at)
        ])
        let report =
            #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Sign-in now lands on the page you came from."}}"#
        let row = #"{"seq":1,"at":"2027-01-01T00:00:00Z","kind":"acp","data":\#(report)}"#
        // A step, then a message of only spaces: the report stays the last thing it said.
        let call = #"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"ls","kind":"execute"}"#
        let blank = #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"  "}}"#
        let later = [(2, call), (3, blank)].map { seq, data in
            #"{"seq":\#(seq),"at":"2027-01-01T00:00:00Z","kind":"acp","data":\#(data)}"#
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        stores.histories.load(
            "a", rows: try ([row] + later).map { try decoder.decode(SessionUpdateRow.self, from: Data($0.utf8)) })
        return SessionsModel(stores: stores, defaults: defaults, remembers: false) { connection }
    }

    private func sent(_ core: GatedCore, _ path: String) async throws -> [String: Any] {
        for _ in 0..<300 where !(await core.holds(path)) { try await Task.sleep(for: .milliseconds(10)) }
        let data = try #require(await core.sent(path))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func theSheetStartsFromTheSessionsOwnWordsAndSendsWhatWasChosen() async throws {
        let core = GatedCore()
        let defaults = Scratch().defaults
        let model = try model(core, defaults: defaults)

        // Nothing is pushed by asking: the sheet opens on the session, filled from what it knows.
        model.askPullRequest("a")
        let ask = try #require(model.pullRequestAsk)
        #expect(model.selection == "a" && ask.kind == .open)
        var words = model.pullRequestStart(ask)
        #expect(
            words
                == PullRequestWords(
                    title: "Fix the login redirect", body: "Sign-in now lands on the page you came from.",
                    base: "release/2", draft: true))

        // A new title, no description (Core writes it), and ready for review.
        words.title = "Land sign-in where it started"
        words.body = " "
        words.draft = false
        // A push that fails (here, an answer with no session) keeps the sheet, and says why.
        let failing = Task { await model.openPullRequest(from: ask, words) }
        _ = try await sent(core, "/pr")
        await core.release("/pr")
        await failing.value
        #expect(model.pullRequestAsk == ask && model.problem != nil)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        await core.reply("/pr", json: try encoder.encode(try #require(model.stores.sessions["a"])))
        let opening = Task { await model.openPullRequest(from: ask, words) }
        let body = try await sent(core, "/pr")
        #expect(body["title"] as? String == "Land sign-in where it started" && body["body"] == nil)
        #expect(body["base"] as? String == "release/2" && body["draft"] as? Bool == false)
        #expect(body["branch"] as? String == "fix/login")
        await core.release("/pr")
        await opening.value
        // The sheet closed, and the draft choice the person changed is the one Settings now hold.
        #expect(model.pullRequestAsk == nil && !Prefs.prDraft.read(defaults))

        // Across repos the same words go to each repo, and each keeps its own base.
        #expect(model.pullRequestStart(PullRequestAsk(session: "a", kind: .openAll)).base.isEmpty)
    }
}
