import AinkradUI
import Foundation
import Observation

/// An agent Core can hold a login for, as Logins lists it.
struct LoginAgent: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let symbol: String
    /// Whose account the browser signs in with.
    let account: String
    /// It also takes an API key.
    let takesKey: Bool
    /// It signs in in the browser; without, an API key is its only login.
    var browser = true
    /// OpenCode: its login is the API key of any provider it can use, picked from its list.
    var providers = false

    static let all = [
        LoginAgent(
            id: "claude", name: "Claude Code", symbol: "asterisk", account: "your Claude account", takesKey: true),
        LoginAgent(id: "codex", name: "Codex", symbol: "terminal", account: "your ChatGPT account", takesKey: true),
        LoginAgent(
            id: "opencode", name: "OpenCode", symbol: "chevron.left.forwardslash.chevron.right",
            account: "your OpenCode account", takesKey: true, browser: false, providers: true),
        // Antigravity (`agy`): a Google sign-in (its page shows a code to paste back), or a Gemini API key.
        LoginAgent(
            id: "gemini", name: "Antigravity", symbol: "sparkle", account: "your Google account", takesKey: true),
    ]

    static func named(_ id: String) -> LoginAgent {
        all.first { $0.id == id }
            ?? LoginAgent(id: id, name: id.capitalized, symbol: "key", account: "your account", takesKey: false)
    }
}

/// What saving an API key came to: the account Core added, or why not.
enum LoginKeyResult: Sendable {
    case saved(id: String, label: String)
    case failed(String)
}

/// A key the sheet saves on Core: the agent's own API key, or a variable it reads (an OpenCode provider's key).
enum LoginSecret: Equatable, Sendable {
    case key(String)
    case variable(name: String, value: String, label: String)
}

/// One agent login sheet at work: drives `ainkrad login <agent> --json` through its steps, or saves an API key.
@MainActor @Observable
final class LoginFlow: Identifiable {
    let agent: LoginAgent
    /// Add Account…: another account for an agent that has one (the sheet's title says so).
    let adding: Bool
    /// Log In Again: the account whose login this replaces (it keeps its place); nil adds or logs in.
    let replacing: String?
    private(set) var machine = LoginMachine()
    var code = ""
    var key = ""
    /// What to call a Claude token's account (a token says no email); empty: "Claude subscription".
    var keyName = ""
    /// The API key is on its way to Core.
    private(set) var saving = false
    /// The account Core added, once done: its id and label (the CLI's done line, or the API key's answer).
    private(set) var added: (id: String?, label: String?)?
    var step: LoginStep { machine.step }
    nonisolated var id: String { agent.id }

    @ObservationIgnored private var process: (any LoginProcess)?
    /// Bumped by each start and each cancel: a launch that finishes after a cancel is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let launch: @MainActor ([String]) async throws(LoginLaunchError) -> any LoginProcess
    @ObservationIgnored private let saveKey: @MainActor (LoginSecret) async -> LoginKeyResult
    @ObservationIgnored private let loadProviders: @MainActor () async throws(LoginLaunchError) -> [OpenCodeProvider]
    /// OpenCode's providers once loaded, or why they couldn't be.
    private(set) var providers: Result<[OpenCodeProvider], LoginLaunchError>?
    /// The provider whose key is asked for (OpenCode's own until another is picked).
    var providerID = OpenCodeProvider.openCode.id
    @ObservationIgnored private let finished: @MainActor () -> Void
    @ObservationIgnored private let copy: @MainActor (String) -> Void

    /// - Parameters:
    ///   - launch: makes the CLI process with what its command adds (`signInArguments`), or says why it can't.
    ///   - saveKey: stores an API key on Core: the account it made or replaced, or why not.
    ///   - finished: Core holds the login now.
    ///   - copy: puts a device code on the clipboard.
    ///   - loadProviders: OpenCode's providers, for its list.
    init(
        agent: LoginAgent, adding: Bool = false, replacing: String? = nil,
        launch: @escaping @MainActor ([String]) async throws(LoginLaunchError) -> any LoginProcess,
        saveKey: @escaping @MainActor (LoginSecret) async -> LoginKeyResult,
        finished: @escaping @MainActor () -> Void,
        copy: @escaping @MainActor (String) -> Void = { CoreClipboard.copy($0) },
        loadProviders: @escaping @MainActor () async throws(LoginLaunchError) -> [OpenCodeProvider] = { [] }
    ) {
        self.agent = agent
        self.adding = adding
        self.replacing = replacing
        self.launch = launch
        self.saveKey = saveKey
        self.finished = finished
        self.copy = copy
        self.loadProviders = loadProviders
        // An agent with only a key opens on it.
        if !agent.browser { machine.useKey() }
    }

    /// Open Browser… or Try Again: starts the CLI, which opens the browser.
    func openBrowser() async {
        stopProcess()
        code = ""
        machine.started()
        generation += 1
        let mine = generation
        do {
            let process = try await launch(signInArguments)
            // Cancelled (or started again) while it was launching: nothing runs.
            guard generation == mine, machine.step == .waiting else { return }
            self.process = process
            try process.start(
                line: { [weak self] text in self?.heard(text) },
                ended: { [weak self] in self?.ended() })
        } catch {
            process = nil
            machine.failed(error.message)
        }
    }

    private func heard(_ text: String) {
        guard let line = LoginLine.parse(text) else { return }
        if case .done(_, let id, let label) = line { added = (id, label) }
        // The browser asks for it: it goes on the clipboard, ready to paste there.
        if case .device(let code) = line, machine.step == .waiting { copy(code) }
        switch machine.take(line) {
        // The CLI opened the browser itself; the sheet only waits.
        case .openBrowser: break
        case .finished: done()
        case nil: break
        }
    }

    private func ended() {
        process = nil
        machine.ended()
    }

    /// Continue: the code goes to the CLI, which hands it to the agent.
    func sendCode() {
        let text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard machine.step == .code, !text.isEmpty else { return }
        process?.send(text + "\n")
        machine.sentCode()
    }

    /// Text copied while the sheet asks for the code: one that looks like a code is filled in and sent.
    func copied(_ text: String?) {
        guard machine.step == .code, let text, Self.looksLikeCode(text) else { return }
        code = text
        sendCode()
    }

    /// A login code's own shape, so a password or a path copied meanwhile never goes in: one word, not a link, and
    /// either Claude Code's `<code>#<state>` or Google's `4/…` (Gemini CLI's).
    static func looksLikeCode(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (16...2048).contains(text.count), !text.contains(where: \.isWhitespace), !text.contains("://") else {
            return false
        }
        let halves = text.split(separator: "#", omittingEmptySubsequences: false)
        return text.hasPrefix("4/") || (halves.count == 2 && halves.allSatisfy { $0.count >= 8 })
    }

    func useKey() {
        stopProcess()
        machine.useKey()
    }

    func useBrowser() { machine.useBrowser() }

    /// Try Again on the error step: back to the API key when that was what failed, else the browser again.
    func tryAgain() async {
        if machine.failedOnKey { useKey() } else { await openBrowser() }
    }

    /// OpenCode's providers for the picker, asked for once per sheet; until then (or without OpenCode) its own key.
    func loadTheProviders() async {
        guard agent.providers, providers == nil else { return }
        do throws(LoginLaunchError) {
            providers = .success(OpenCodeProvider.ordered(try await loadProviders()))
        } catch {
            providers = .failure(error)
        }
    }

    /// The providers to pick from: the loaded list, else OpenCode's own.
    var providerChoices: [OpenCodeProvider] {
        guard case .success(let all) = providers, !all.isEmpty else { return [.openCode] }
        return all
    }

    var provider: OpenCodeProvider { providerChoices.first { $0.id == providerID } ?? .openCode }

    /// What the login command adds: the picked provider's browser sign-in, for OpenCode.
    var signInArguments: [String] { agent.providers ? provider.signInArguments : [] }

    /// Claude takes the token `claude setup-token` prints (a subscription, not an API key) in the same field: it
    /// was the only login that works on a machine without a browser, and there was nowhere to paste it.
    static func secret(_ agent: String, _ text: String, name: String = "") -> LoginSecret {
        guard agent == "claude", text.hasPrefix("sk-ant-oat") else { return .key(text) }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return .variable(
            name: "CLAUDE_CODE_OAUTH_TOKEN", value: text, label: name.isEmpty ? "Claude subscription" : name)
    }

    /// Save: the key goes to Core (`POST /logins`, or `PUT /logins/{id}` on Log In Again). A refused key is cleared.
    func saveTheKey() async {
        let text = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard machine.step == .key, !text.isEmpty, !saving else { return }
        let secret: LoginSecret =
            agent.providers
            ? .variable(name: provider.variable, value: text, label: "\(provider.name) · OpenCode")
            : Self.secret(agent.id, text, name: keyName)
        saving = true
        defer { saving = false }
        switch await saveKey(secret) {
        case .failed(let problem):
            key = ""
            machine.failed(problem)
        case .saved(let id, let label):
            key = ""
            added = (id, label)
            machine.keySaved()
            finished()
        }
    }

    private func done() {
        stopProcess()
        finished()
    }

    /// Cancel or Esc: the CLI stops (its settings file goes with it), and a launch still on its way is dropped.
    func cancel() {
        generation += 1
        stopProcess()
    }

    private func stopProcess() {
        let running = process
        process = nil
        running?.stop()
    }
}
