import Foundation
import Testing

@testable import AinkradMac

/// The agent login sheet's driver: the CLI's JSON lines, the steps they lead to, and the process around them.
@MainActor
struct LoginDriverTests {
    @Test func readsTheFourLines() {
        #expect(
            LoginLine.parse(#"{"step":"open","url":"https://claude.ai/oauth?x=1"}"#)
                == .open(URL(string: "https://claude.ai/oauth?x=1")!))
        #expect(LoginLine.parse(#"{"step":"code"}"#) == .code)
        #expect(LoginLine.parse(#" {"step":"done","version":3} "#) == .done(version: 3))
        #expect(
            LoginLine.parse(#"{"step":"done","version":1,"id":"lgn_1","label":"work@x"}"#)
                == .done(version: 1, id: "lgn_1", label: "work@x"))
        #expect(LoginLine.parse(#"{"step":"error","message":"Timed out"}"#) == .error("Timed out"))
    }

    @Test func ignoresAnythingElse() {
        #expect(LoginLine.parse("Opening your browser…") == nil)
        #expect(LoginLine.parse("") == nil)
        #expect(LoginLine.parse(#"{"step":"open","url":"file:///etc/passwd"}"#) == nil)
        #expect(LoginLine.parse(#"{"step":"later"}"#) == nil)
    }

    @Test func theMachineWalksBrowserCodeDone() {
        var machine = LoginMachine()
        #expect(machine.take(.code) == nil && machine.step == .start)
        machine.started()
        #expect(
            machine.take(.open(URL(string: "https://x.example")!)) == .openBrowser(URL(string: "https://x.example")!))
        #expect(machine.step == .waiting)
        _ = machine.take(.code)
        #expect(machine.step == .code)
        machine.sentCode()
        #expect(machine.step == .waiting)
        #expect(machine.take(.done(version: 2)) == .finished(version: 2) && machine.step == .done)
        machine.ended()
        #expect(machine.step == .done)
        #expect(machine.take(.error("late")) == nil && machine.step == .done)
    }

    @Test func anEndWithoutDoneIsAFailure() {
        var machine = LoginMachine()
        machine.started()
        machine.ended()
        #expect(machine.step == .failed(LoginStep.unfinished))
        var errored = LoginMachine()
        errored.started()
        _ = errored.take(.error("The agent refused the code."))
        errored.ended()
        #expect(errored.step == .failed("The agent refused the code."))
    }

    @Test func theFlowDrivesTheProcess() async {
        let fake = FakeProcess()
        var finished = 0
        let flow = LoginFlow(
            agent: LoginAgent.named("claude"), launch: { _ in fake },
            saveKey: { _ in .saved(id: "l", label: "l") }, finished: { finished += 1 })
        await flow.openBrowser()
        #expect(fake.started && flow.step == .waiting)
        // The CLI opens the browser itself: the sheet keeps waiting.
        fake.say(#"{"step":"open","url":"https://claude.ai/login"}"#)
        #expect(flow.step == .waiting)
        fake.say(#"{"step":"code"}"#)
        #expect(flow.step == .code)
        flow.code = " cl-7Q2M "
        flow.sendCode()
        #expect(fake.written == ["cl-7Q2M\n"] && flow.step == .waiting)
        fake.say(#"{"step":"done","version":1,"id":"lgn_2","label":"work@river.dev"}"#)
        #expect(flow.step == .done && finished == 1 && fake.stopped)
        #expect(flow.added?.label == "work@river.dev")
    }

    @Test func aCodeCopiedInTheBrowserGoesInByItself() async {
        let fake = FakeProcess()
        let flow = LoginFlow(
            agent: LoginAgent.named("claude"), launch: { _ in fake },
            saveKey: { _ in .saved(id: "l", label: "l") }, finished: {})
        await flow.openBrowser()
        // Before the agent asks, and anything that isn't a code, is left alone.
        flow.copied("aB3dE5fG7hJ9kL1mN3pQ5r#sT7uV9wX1yZ3")
        fake.say(#"{"step":"code"}"#)
        let others = [
            "https://claude.ai/oauth/code/callback?code=x", "a sentence someone copied", "short", nil,
            "Tr0ub4dor&3-correct-horse", "/Users/river/projects/demo", "9fceb02d0ae598e95dc970b74767f19372d61af8",
        ]
        for other in others {
            flow.copied(other)
        }
        #expect(fake.written.isEmpty && flow.step == .code)
        flow.copied(" aB3dE5fG7hJ9kL1mN3pQ5r#sT7uV9wX1yZ3\n")
        #expect(fake.written == ["aB3dE5fG7hJ9kL1mN3pQ5r#sT7uV9wX1yZ3\n"] && flow.step == .waiting)
        #expect(LoginFlow.looksLikeCode("4/0AVMBsJh-made-up-google-code"))
        // A refused code comes back as the agent's words, with Try Again.
        fake.say(#"{"step":"error","message":"That code wasn't accepted."}"#)
        #expect(flow.step == .failed("That code wasn't accepted."))
    }

    @Test func codexShowsItsDeviceCodeUntilTheBrowserIsDone() async {
        #expect(LoginLine.parse(#"{"step":"device","code":"AB12-CD34E"}"#) == .device("AB12-CD34E"))
        #expect(LoginLine.parse(#"{"step":"device"}"#) == nil)
        let fake = FakeProcess()
        var finished = 0
        var copied: [String] = []
        let flow = LoginFlow(
            agent: LoginAgent.named("codex"), launch: { _ in fake },
            saveKey: { _ in .saved(id: "l", label: "l") }, finished: { finished += 1 }, copy: { copied.append($0) })
        await flow.openBrowser()
        fake.say(#"{"step":"device","code":"AB12-CD34E"}"#)
        #expect(copied == ["AB12-CD34E"])
        fake.say(#"{"step":"open","url":"https://auth.openai.com/codex/device"}"#)
        #expect(flow.step == .device("AB12-CD34E") && fake.written.isEmpty)
        fake.say(#"{"step":"done","version":1,"id":"lgn_3","label":"river@example.com"}"#)
        #expect(flow.step == .done && finished == 1)
    }

    /// Antigravity signs in with Google (its page shows a code to paste back) or takes a Gemini API key.
    @Test func antigravitySignsInWithGoogleOrTakesAGeminiKey() {
        let agent = LoginAgent.named("gemini")
        let flow = LoginFlow(
            agent: agent, launch: { _ in FakeProcess() }, saveKey: { _ in .saved(id: "l", label: "l") }, finished: {})
        #expect(agent.name == "Antigravity" && agent.browser && agent.takesKey)
        #expect(flow.step == .start)
    }

    @Test func openCodeTakesTheKeyOfAnyProviderItUses() async {
        let anthropic = OpenCodeProvider(id: "anthropic", name: "Anthropic", env: ["ANTHROPIC_API_KEY"], browser: [])
        let zed = OpenCodeProvider(id: "zed", name: "Zed", env: ["ZED_KEY"], browser: [])
        let vault = OpenCodeProvider(id: "vault", name: "Vault", env: [], browser: [])
        var saved: LoginSecret?
        let flow = LoginFlow(
            agent: LoginAgent.named("opencode"), launch: { _ in FakeProcess() },
            saveKey: {
                saved = $0
                return .saved(id: "l", label: "l")
            }, finished: {}, loadProviders: { [zed, vault, anthropic, .openCode] })
        // It opens on the key, OpenCode's own picked, before the list has loaded.
        #expect(flow.step == .key && flow.provider == .openCode)
        await flow.loadTheProviders()
        // OpenCode's own and the well known first; one with no key variable is left out.
        #expect(flow.providerChoices.map(\.id) == ["opencode", "anthropic", "zed"])

        flow.providerID = "anthropic"
        flow.key = " made-up-key "
        await flow.saveTheKey()
        #expect(saved == .variable(name: "ANTHROPIC_API_KEY", value: "made-up-key", label: "Anthropic · OpenCode"))
        #expect(flow.step == .done)
    }

    @Test func openCodeSignsInToAProviderInTheBrowser() async {
        let copilot = OpenCodeProvider(
            id: "github-copilot", name: "GitHub Copilot", env: ["GITHUB_TOKEN"],
            browser: [.init(id: "device", label: "Login with GitHub Copilot", answers: ["deploymentType=github.com"])])
        let openAI = OpenCodeProvider(
            id: "openai", name: "OpenAI", env: ["OPENAI_API_KEY"],
            browser: [
                .init(id: "chatgpt-browser", label: "Codex browser (legacy)"),
                .init(id: "chatgpt-token-sharing", label: "Sign in with ChatGPT"),
            ])
        let fake = FakeProcess()
        let flow = LoginFlow(
            agent: LoginAgent.named("opencode"), launch: { _ in fake }, saveKey: { _ in .saved(id: "l", label: "l") },
            finished: {}, copy: { _ in }, loadProviders: { [copilot, openAI] })
        await flow.loadTheProviders()
        flow.providerID = "github-copilot"
        #expect(
            flow.signInArguments == [
                "--provider", "github-copilot", "--method", "device", "--answer", "deploymentType=github.com",
            ])
        // The legacy one is passed over.
        flow.providerID = "openai"
        #expect(flow.signInArguments == ["--provider", "openai", "--method", "chatgpt-token-sharing"])
        // A provider with only a key has no browser sign-in.
        flow.providerID = "opencode"
        #expect(flow.signInArguments.isEmpty)

        flow.providerID = "github-copilot"
        await flow.openBrowser()
        fake.say(#"{"step":"device","code":"WXYZ-9876"}"#)
        #expect(flow.step == .device("WXYZ-9876"))
    }

    @Test func withoutItsListOpenCodeStillTakesItsOwnKey() async {
        var saved: LoginSecret?
        let flow = LoginFlow(
            agent: LoginAgent.named("opencode"), launch: { _ in FakeProcess() },
            saveKey: {
                saved = $0
                return .failed("No.")
            }, finished: {},
            loadProviders: { () async throws(LoginLaunchError) -> [OpenCodeProvider] in throw .noBinary })
        await flow.loadTheProviders()
        #expect(flow.providers == .failure(.noBinary) && flow.providerChoices == [.openCode])
        flow.key = "made-up-key"
        await flow.saveTheKey()
        #expect(
            saved == .variable(name: "OPENCODE_API_KEY", value: "made-up-key", label: "OpenCode Console · OpenCode"))
        // A refused key: Try Again asks for it again.
        await flow.tryAgain()
        #expect(flow.step == .key)
    }

    @Test func anOlderCoreSaysToUpdateForATokenLogin() {
        #expect(GitHubModel.tokenProblem(.unexpected(status: 405)).contains("Update Core"))
        #expect(!GitHubModel.tokenProblem(.unreachable).contains("Update Core"))
    }

    @Test func theProcessEndingEarlySaysSo() async {
        let fake = FakeProcess()
        let flow = LoginFlow(
            agent: LoginAgent.named("codex"), launch: { _ in fake }, saveKey: { _ in .saved(id: "l", label: "l") },
            finished: {})
        await flow.openBrowser()
        fake.end()
        #expect(flow.step == .failed(LoginStep.unfinished))
    }

    @Test func aMissingBinaryIsAClearError() async {
        let flow = LoginFlow(
            agent: LoginAgent.named("claude"),
            launch: { (_: [String]) async throws(LoginLaunchError) -> any LoginProcess in
                throw .noBinary
            }, saveKey: { _ in .saved(id: "l", label: "l") }, finished: {})
        await flow.openBrowser()
        #expect(flow.step == .failed(LoginLaunchError.noBinary.message))
    }

    @Test func cancelDuringLaunchStartsNothing() async {
        let fake = FakeProcess()
        var flow: LoginFlow?
        flow = LoginFlow(
            agent: LoginAgent.named("claude"),
            launch: { (_: [String]) async throws(LoginLaunchError) -> any LoginProcess in
                flow?.cancel()
                return fake
            }, saveKey: { _ in .saved(id: "l", label: "l") }, finished: {})
        await flow?.openBrowser()
        #expect(!fake.started)
    }

    @Test func theSettingsFileIsPrivateFromItsFirstByteAndSweptAtLaunch() throws {
        let scratch = Scratch()
        try FileManager.default.createDirectory(at: scratch.folder, withIntermediateDirectories: true)
        let file = scratch.folder.appending(path: "\(CLILoginProcess.configPrefix)x.json")
        #expect(CLILoginProcess.writePrivate(Data("{}".utf8), to: file))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(!CLILoginProcess.writePrivate(Data("{}".utf8), to: file), "an existing name is never reused")
        let other = scratch.folder.appending(path: "keep.json")
        FileManager.default.createFile(atPath: other.path, contents: Data())
        CLILoginProcess.sweepLeftovers(in: scratch.folder)
        #expect(
            !FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: other.path))
    }

    /// The settings files have a folder of their own: sweeping it at launch and quit never lists the whole
    /// temporary folder (200,000 files took 1.7 s on the main thread: the quit's freeze).
    @Test func theLoginSweepListsOnlyItsOwnFolder() {
        let temp = FileManager.default.temporaryDirectory.standardizedFileURL
        #expect(CLILoginProcess.folder.standardizedFileURL != temp)
        #expect(CLILoginProcess.folder.deletingLastPathComponent().standardizedFileURL == temp)
    }

    /// Settings files an older build left in the temporary folder itself go once, matched by name, at most `cap`.
    @Test func filesInTheOldPlaceGoOnceByNameOnly() throws {
        let scratch = Scratch()
        let fm = FileManager.default
        try fm.createDirectory(at: scratch.folder, withIntermediateDirectories: true)
        for name in [
            "ainkrad-login-a.json", "ainkrad-login-b.json", "ainkrad-login-c.json", "keep.json",
            "ainkrad-login-d.txt",
        ] {
            fm.createFile(atPath: scratch.folder.appending(path: name).path, contents: Data())
        }
        CLILoginProcess.sweepOldPlaceOnce(in: scratch.folder, defaults: scratch.defaults, cap: 2)
        let left = Set(try fm.contentsOfDirectory(atPath: scratch.folder.path))
        #expect(left.filter { $0.hasSuffix(".json") && $0.hasPrefix("ainkrad-login-") }.count == 1, "two at most")
        #expect(left.contains("keep.json") && left.contains("ainkrad-login-d.txt"))
        fm.createFile(atPath: scratch.folder.appending(path: "ainkrad-login-e.json").path, contents: Data())
        CLILoginProcess.sweepOldPlaceOnce(in: scratch.folder, defaults: scratch.defaults, cap: 2)
        #expect(fm.fileExists(atPath: scratch.folder.appending(path: "ainkrad-login-e.json").path), "once only")
    }

    @Test func cancelStopsTheProcess() async {
        let fake = FakeProcess()
        let flow = LoginFlow(
            agent: LoginAgent.named("claude"), launch: { _ in fake }, saveKey: { _ in .saved(id: "l", label: "l") },
            finished: {})
        await flow.openBrowser()
        flow.cancel()
        #expect(fake.stopped)
    }

    @Test func anAPIKeyGoesToCore() async {
        var saved: [LoginSecret] = []
        var finished = 0
        let flow = LoginFlow(
            agent: LoginAgent.named("claude"), launch: { _ in FakeProcess() },
            saveKey: { key in
                saved.append(key)
                return key == .key("bad") ? .failed("Core refused it.") : .saved(id: "lgn_9", label: "API key")
            }, finished: { finished += 1 })
        flow.useKey()
        flow.key = "  sk-test  "
        await flow.saveTheKey()
        #expect(saved == [.key("sk-test")] && flow.step == .done && finished == 1 && flow.key.isEmpty)
        #expect(flow.added?.id == "lgn_9")
        flow.useKey()
        flow.key = "bad"
        await flow.saveTheKey()
        #expect(flow.step == .failed("Core refused it.") && finished == 1)
    }

    @Test func findsTheBinaryInOrder() {
        let bundle = URL(fileURLWithPath: "/Applications/Ainkrad.app")
        let dev = URL(fileURLWithPath: "/repo/config/rust/target/debug/ainkrad")
        func find(_ present: Set<String>) -> String? {
            CLILoginProcess.findBinary(bundle: bundle, path: "/a:/b", devBuild: dev) { present.contains($0.path) }?.path
        }
        #expect(
            find(["/Applications/Ainkrad.app/Contents/Helpers/ainkrad", "/b/ainkrad"])
                == "/Applications/Ainkrad.app/Contents/Helpers/ainkrad")
        // The dev build wins over an older installed one; relative PATH entries are never used.
        #expect(find(["/b/ainkrad", dev.path]) == dev.path)
        #expect(find(["/b/ainkrad"]) == "/b/ainkrad")
        let relative = CLILoginProcess.findBinary(bundle: bundle, path: "bin:/b", devBuild: nil) {
            $0.path.hasSuffix("bin/ainkrad")
        }
        #expect(relative?.path == "/usr/local/bin/ainkrad")
        #expect(find([]) == nil)
    }

    @Test func theLoginFindsAgentsAnAppOpenedFromFinderWouldMiss() {
        // launchd's PATH lacks where agents install; what is already there keeps its place.
        #expect(
            CLILoginProcess.searchPath("/usr/bin:/opt/homebrew/bin", home: "/Users/river")
                == "/usr/bin:/opt/homebrew/bin:/Users/river/.local/bin:/usr/local/bin")
    }

    @Test func theRealProcessRemovesItsSettingsFile() async throws {
        // A stand-in CLI: prints the steps, checks the settings file it was given is private, then ends.
        let scratch = Scratch()
        try FileManager.default.createDirectory(at: scratch.folder, withIntermediateDirectories: true)
        let script = scratch.folder.appending(path: "ainkrad")
        try """
        #!/bin/sh
        mode=$(stat -f %Lp "$AINKRAD_CLI_CONFIG")
        echo "{\\"step\\":\\"code\\"}"
        read code
        echo "{\\"step\\":\\"error\\",\\"message\\":\\"$mode $code\\"}"
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let process = CLILoginProcess(
            binary: script, agent: "claude",
            connection: CLIConnection(coreURL: "http://127.0.0.1:1", coreName: "Test", deviceID: "dev", token: "t"))
        var lines: [String] = []
        var ended = false
        try process.start(
            line: { text in
                lines.append(text)
                if text.contains("code") && lines.count == 1 { process.send("abc\n") }
            }, ended: { ended = true })
        for _ in 0..<100 where !ended { try await Task.sleep(for: .milliseconds(50)) }
        #expect(ended)
        #expect(lines.last?.contains("600 abc") == true)
        let left = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
        #expect(!left.contains { $0.hasPrefix("ainkrad-login-") })
    }
}

/// Stands in for `ainkrad login --json`: the test says its lines and ends it.
@MainActor
final class FakeProcess: LoginProcess {
    private var line: (@MainActor (String) -> Void)?
    private var ended: (@MainActor () -> Void)?
    private(set) var started = false
    private(set) var stopped = false
    private(set) var written: [String] = []

    func start(line: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor () -> Void)
        throws(LoginLaunchError)
    {
        started = true
        self.line = line
        self.ended = ended
    }

    func send(_ text: String) { written.append(text) }

    func stop() {
        stopped = true
        end()
    }

    func say(_ text: String) { line?(text) }

    func end() {
        let ended = self.ended
        self.ended = nil
        ended?()
    }
}

@MainActor struct ClaudeTokenTests {
    @Test func aSetupTokenIsASubscription() {
        #expect(
            LoginFlow.secret("claude", "sk-ant-oat01-abc")
                == .variable(name: "CLAUDE_CODE_OAUTH_TOKEN", value: "sk-ant-oat01-abc", label: "Claude subscription"))
        #expect(LoginFlow.secret("claude", "sk-ant-api03-x") == .key("sk-ant-api03-x"))
        #expect(LoginFlow.secret("codex", "sk-ant-oat01-abc") == .key("sk-ant-oat01-abc"))
    }

    @Test func aNamedTokenKeepsItsName() {
        #expect(
            LoginFlow.secret("claude", "sk-ant-oat01-abc", name: " me@example.com ")
                == .variable(name: "CLAUDE_CODE_OAUTH_TOKEN", value: "sk-ant-oat01-abc", label: "me@example.com"))
    }
}
