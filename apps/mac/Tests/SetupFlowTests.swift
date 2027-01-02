import AinkradKit
import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

@testable import AinkradMac

/// Setup against a scripted Core: pairing, what a failure says, the guide's pair step, and the first machine.
@MainActor
struct SetupFlowTests {
    static let link = "ainkrad://pair?core=http://127.0.0.1:7420&code=K7QF-2M9X"
    /// Kept for the whole test: letting go of it wipes the defaults.
    let scratch = Scratch()

    @Test func aGoodLinkPairsAndMovesToTheFirstMachine() async throws {
        let core = FakeCore(["/health": [.health], "/pair/claim": [.claimed]])
        let (setup, account, tokens) = make(core)
        setup.linkText = Self.link
        await setup.connect()
        #expect(setup.page == .firstMachine)
        #expect(setup.problem == nil)
        #expect(account.connection != nil)
        #expect(tokens.saved == "ak_app_new")
    }

    @Test func aUsedCodeSaysSoAndStays() async throws {
        let core = FakeCore([
            "/health": [.health],
            "/pair/claim": [.json(422, #"{"error":{"code":"invalid","message":"No.","fields":{"code":["used"]}}}"#)],
        ])
        let (setup, account, _) = make(core)
        setup.linkText = Self.link
        await setup.connect()
        #expect(setup.page == .connect)
        #expect(setup.problem?.title == "That code didn't work.")
        #expect(account.connection == nil)
    }

    @Test func thePairStepConnectsWithALinkCopiedEarlier() async throws {
        let core = FakeCore(["/health": [.health], "/pair/claim": [.claimed]])
        let (setup, _, _) = make(core)
        setup.go(.install)
        setup.noticed(clipboard: Self.link)
        setup.go(.pair)
        try await until { setup.page == .firstMachine }
    }

    @Test func theMachineWatchSurvivesABlipAndIgnoresMachinesAlreadyThere() async throws {
        let core = FakeCore([
            "/health": [.health], "/pair/claim": [.claimed],
            "/runners": [.runners([]), .runners(["old"]), .failure, .runners(["old"]), .runners(["old", "studio"])],
            "/pair/codes": [
                .json(
                    200,
                    #"{"code":"J0IN-CODE","expires_at":"2026-12-10T10:10:00Z","install":"curl -fsSL https://core.example/j/J0IN-CODE | sh"}"#
                )
            ],
        ])
        let (setup, _, _) = make(core)
        setup.linkText = Self.link
        await setup.connect()
        // It keeps watching until the step ends: more machines can join.
        let watch = Task { await setup.watchForMachine(every: .milliseconds(5)) }
        defer { watch.cancel() }
        try await until { !setup.joined.isEmpty }
        #expect(setup.joinLine == "curl -fsSL https://core.example/j/J0IN-CODE | sh")
        #expect(setup.joined.map(\.name) == ["studio"])
        #expect(!setup.joinFailed)
    }

    @Test func moreThanOneMachineJoinsBeforeTheStepEnds() async throws {
        let core = FakeCore([
            "/health": [.health], "/pair/claim": [.claimed],
            "/runners": [.runners([]), .runners([]), .runners(["studio"]), .runners(["studio", "laptop"])],
            "/pair/codes": [
                .json(200, #"{"code":"J0IN-CODE","expires_at":"2026-12-10T10:10:00Z","install":"curl j | sh"}"#)
            ],
        ])
        let (setup, _, _) = make(core)
        setup.linkText = Self.link
        await setup.connect()
        let watch = Task { await setup.watchForMachine(every: .milliseconds(5)) }
        defer { watch.cancel() }
        try await until { setup.joined.count == 2 }
        #expect(setup.joined.map(\.name) == ["studio", "laptop"])
        #expect(setup.joinedTitle == "2 machines")
        #expect(!setup.finished)
    }

    @Test func aCoreWithAMachineOnlineSkipsTheMachineStep() async throws {
        let core = FakeCore(["/health": [.health], "/pair/claim": [.claimed], "/runners": [.runners(["studio"])]])
        let (setup, _, _) = make(core)
        setup.linkText = Self.link
        await setup.connect()
        #expect(setup.finished)
    }

    @Test func removingThisMacOnCoreForgetsThePairingAtOnce() async throws {
        let core = FakeCore(["/health": [.health], "/pair/claim": [.claimed], "/runners": [.runners(["studio"])]])
        let (setup, account, tokens) = make(core)
        setup.linkText = Self.link
        await setup.connect()
        var signedOut = 0
        account.onSignedOut = { signedOut += 1 }
        account.heard(try revoked("dev_other"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(account.connection != nil && !tokens.removed)
        account.heard(try revoked("dev_1"))
        try await until { account.connection == nil }
        #expect(tokens.removed && signedOut == 1, "Setup starts over")
    }

    @Test func theTopBarFollowsTheLiveLinkAndReadsCoreAgainWhenItIsBack() async {
        let me =
            #"{"device":{"id":"dev_1","name":"Mac","kind":"app","platform":"macos-arm64","created_at":"2026-12-10T10:00:00Z"},"core":{"name":"Home","version":"0.1.1","api":1}}"#
        let newer = FakeCore.Reply.json(200, #"{"ok":true,"api":1,"version":"0.1.1","name":"Home"}"#)
        // Launched while Core is down; it comes back on a newer version (an update it ran).
        let core = FakeCore(["/health": [.failure, newer], "/me": [.json(200, me)]])
        scratch.defaults.set("http://127.0.0.1:7420", forKey: CoreAccount.endpointKey)
        let shell = ShellModel(defaults: scratch.defaults)
        let account = CoreAccount(
            shell: shell, defaults: scratch.defaults, tokens: MemoryTokens("ak_app_old"), transport: core)
        await account.restore()
        #expect(shell.link == .reconnecting)
        await account.linked(true)
        #expect(shell.link == .connected && shell.coreVersion == "0.1.1")
        await account.linked(false)
        #expect(shell.link == .reconnecting)
    }

    private func revoked(_ device: String) throws -> Event {
        try Event(
            json: Data(
                #"{"seq":9,"at":"2026-12-10T10:00:00Z","kind":"device.revoked","subject":"\#(device)","data":{}}"#.utf8)
        )
    }

    @Test func restoreForgetsARevokedTokenAndFlagsAnOldCore() async throws {
        let revoked = FakeCore([
            "/health": [.health], "/me": [.json(401, #"{"error":{"code":"unauthenticated","message":"Revoked."}}"#)],
        ])
        let (_, account, tokens) = make(revoked, savedToken: "ak_app_old")
        await account.restore()
        #expect(account.connection == nil)
        #expect(tokens.removed)

        let old = FakeCore(["/health": [.json(200, #"{"ok":true,"api":0,"version":"0.0.1","name":"Home"}"#)]])
        let other = Scratch()
        other.defaults.set("http://127.0.0.1:7420", forKey: CoreAccount.endpointKey)
        let shell = ShellModel(defaults: other.defaults)
        let oldAccount = CoreAccount(
            shell: shell, defaults: other.defaults, tokens: MemoryTokens("ak_app_old"), transport: old)
        await oldAccount.restore()
        #expect(shell.link == .updateCore)
    }

    private func make(_ core: FakeCore, savedToken: String? = nil) -> (SetupModel, CoreAccount, MemoryTokens) {
        let tokens = MemoryTokens(savedToken)
        if savedToken != nil { scratch.defaults.set("http://127.0.0.1:7420", forKey: CoreAccount.endpointKey) }
        let account = CoreAccount(
            shell: ShellModel(defaults: scratch.defaults), defaults: scratch.defaults, tokens: tokens,
            transport: core)
        return (SetupModel(account: account), account, tokens)
    }

    private func until(_ done: @MainActor () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(done())
    }
}

/// A Core that answers each path with its next scripted reply (the last one repeats).
actor FakeCore: ClientTransport {
    enum Reply {
        case json(Int, String)
        case failure

        static let health = json(200, #"{"ok":true,"api":1,"version":"0.1.0","name":"Home"}"#)
        static let claimed = json(
            200,
            #"{"token":"ak_app_new","device":{"id":"dev_1","name":"Mac","kind":"app","platform":"macos-arm64","created_at":"2026-12-10T10:00:00Z"}}"#
        )
        static func runners(_ names: [String]) -> Self {
            let rows = names.map {
                #"{"id":"run_\#($0)","name":"\#($0)","platform":"linux-x64","online":true,"agents":[{"id":"claude","name":"Claude","ready":true}],"version":"0.1.0","last_seen_at":null}"#
            }
            return json(200, "[" + rows.joined(separator: ",") + "]")
        }
    }

    private var replies: [String: [Reply]]
    /// The body of the last request to each path.
    private(set) var bodies: [String: Data] = [:]
    /// Every request's path, in order.
    private(set) var paths: [String] = []
    init(_ replies: [String: [Reply]]) { self.replies = replies }

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (
        HTTPResponse, HTTPBody?
    ) {
        let path = request.path ?? ""
        paths.append(path)
        if let body { bodies[path] = try? await Data(collecting: body, upTo: 1 << 20) }
        guard var queue = replies[path], let reply = queue.first else { throw URLError(.cannotConnectToHost) }
        if queue.count > 1 { queue.removeFirst() }
        replies[path] = queue
        switch reply {
        case .json(let status, let text):
            return (
                HTTPResponse(status: .init(code: status), headerFields: [.contentType: "application/json"]),
                HTTPBody(text)
            )
        case .failure:
            throw URLError(.networkConnectionLost)
        }
    }
}

/// A token store in memory.
final class MemoryTokens: TokenStore, @unchecked Sendable {
    // ponytail: unchecked: touched only by one test at a time.
    private(set) var saved: String?
    private(set) var removed = false
    init(_ token: String?) { saved = token }
    func token(for endpoint: CoreEndpoint) throws -> String? { saved }
    func save(_ token: String, for endpoint: CoreEndpoint) throws { saved = token }
    func removeToken(for endpoint: CoreEndpoint) throws {
        saved = nil
        removed = true
    }
}
