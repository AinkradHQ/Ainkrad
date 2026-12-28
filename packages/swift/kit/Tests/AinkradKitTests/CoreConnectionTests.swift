import Foundation
import HTTPTypes
import Testing

@testable import AinkradKit

/// `connect()` checks the API version; every failure arrives as a `CoreError`.
struct CoreConnectionTests {
    @Test func connectAcceptsTheSupportedAPIAndSendsTheToken() async throws {
        let transport = ScriptedTransport([.json(200, #"{"ok":true,"api":1,"version":"0.1.0","name":"Home"}"#)])
        let health = try await connection(transport, token: "ak_app_secret").connect()
        #expect(health.name == "Home")
        let request = try #require(await transport.requests.first)
        #expect(request.path == "/health")  // relative to the endpoint's `/api`
        #expect(request.headerFields[.authorization] == "Bearer ak_app_secret")
    }

    @Test func anotherAPIIsIncompatible() async throws {
        let transport = ScriptedTransport([.json(200, #"{"ok":true,"api":2,"version":"0.9.0","name":"Home"}"#)])
        await #expect(throws: CoreError.incompatible(coreAPI: 2)) { try await connection(transport).connect() }
    }

    @Test func failuresAreCoreErrors() async throws {
        let transport = ScriptedTransport([
            .json(401, #"{"error":{"code":"unauthenticated","message":"Log in again."}}"#),
            .json(404, #"{"error":{"code":"not_found","message":"Project not found."}}"#),
            .failure(.cannotConnectToHost),
        ])
        let core = try connection(transport)
        await #expect(throws: CoreError.unauthenticated) { try await core.call { try await $0.listProjects().ok } }
        await #expect(throws: CoreError.notFound(message: "Project not found.")) {
            try await core.call { try await $0.getProject(path: .init(id: "prj_1")).ok }
        }
        await #expect(throws: CoreError.unreachable) { try await core.call { try await $0.listProjects().ok } }
    }

    /// Core sends `pending_ask` on every session: an open question, or null when there is none.
    @Test func sessionsCarryTheirOpenQuestion() async throws {
        let session = { (ask: String) in
            #"{"id":"ses_1","project_id":"prj_1","runner_id":"dev_1","agent":"claude","title":"Fix it","state":"asking","#
                + #""branch":"ainkrad/fix","branches":[],"mode":null,"archived":false,"pending_ask":\#(ask),"#
                + #""usage":{"input":0,"output":0,"cost_usd":null},"created_at":"2026-12-04T10:00:00Z","updated_at":"2026-12-04T10:00:00Z"}"#
        }
        let ask =
            #"{"ask_id":"ask_1","tool_call":{"toolCallId":"toolu_1","title":"Edit a.rs","kind":"edit"},"options":[{"option_id":"allow","name":"Allow once","kind":"allow_once"}]}"#
        let transport = ScriptedTransport([.json(200, "[\(session(ask)),\(session("null"))]")])
        let sessions = try await connection(transport).call { try await $0.listSessions().ok.body.json }
        #expect(sessions.map(\.pendingAsk?.askId) == ["ask_1", nil])
    }

    /// The New Project branch picker: the default branch and the list; a repo GitHub can't open is `notFound`.
    @Test func githubBranchesDecodeAndAskForTheRepo() async throws {
        let transport = ScriptedTransport([
            .json(
                200,
                #"{"default_branch":"main","branches":[{"name":"main","protected":true},{"name":"feat/x","protected":false}]}"#
            ),
            .json(404, #"{"error":{"code":"not_found","message":"Can't find that repo."}}"#),
        ])
        let core = try connection(transport)
        let answer = try await core.call {
            try await $0.listGithubBranches(path: .init(owner: "example", repo: "demo")).ok.body.json
        }
        #expect(answer.defaultBranch == "main")
        #expect(answer.branches.map(\.name) == ["main", "feat/x"])
        #expect(answer.branches.map(\.protected) == [true, false])
        #expect(await transport.requests.first?.path == "/github/repos/example/demo/branches")
        await #expect(throws: CoreError.notFound(message: "Can't find that repo.")) {
            try await core.call { try await $0.listGithubBranches(path: .init(owner: "x", repo: "gone")).ok }
        }
    }

    @Test(arguments: [
        (409, #"{"error":{"code":"conflict","message":"Ended."}}"#, CoreError.conflict(message: "Ended.")),
        (410, #"{"error":{"code":"cursor_expired","message":"Gone."}}"#, .cursorExpired),
        (
            422, #"{"error":{"code":"invalid","message":"Check.","fields":{"name":["Required."]}}}"#,
            .invalid(message: "Check.", fields: ["name": ["Required."]])
        ),
        (429, #"{"error":{"code":"rate_limited","message":"Wait."}}"#, .rateLimited(message: "Wait.")),
        (503, #"{"error":{"code":"runner_offline","message":"Off."}}"#, .runnerOffline(message: "Off.")),
        (504, #"{"error":{"code":"runner_timeout","message":"Late."}}"#, .runnerTimeout(message: "Late.")),
        (400, #"{"error":{"code":"bad_request","message":"Bad."}}"#, .unexpected(status: 400)),
        (401, "", .unauthenticated),
        (502, "Bad Gateway", .unexpected(status: 502)),
    ])
    func errorBodiesMapToCases(status: Int, body: String, error: CoreError) {
        #expect(CoreError(status: status, body: Data(body.utf8)) == error)
    }
}
