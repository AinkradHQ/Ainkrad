import AppKit
import Foundation

/// One JSON line `ainkrad login <agent> --json` prints (the plan's C1).
enum LoginLine: Equatable, Sendable {
    /// The CLI opened this address in the browser.
    case open(URL)
    /// The agent asks for the code the browser shows: write it, then a newline, to stdin.
    case code
    /// The agent shows a one-time code to enter in the browser (a device login, as Codex's).
    case device(String)
    /// Core holds the login now, at this version, as the account `id` named `label`.
    case done(version: Int, id: String? = nil, label: String? = nil)
    case error(String)

    /// Reads one line; nil for anything that isn't one of the four (a blank line, stray output).
    static func parse(_ line: String) -> LoginLine? {
        struct Wire: Decodable {
            let step: String
            let url: String?
            let version: Int?
            let message: String?
            let id: String?
            let label: String?
            let code: String?
        }
        guard let data = line.trimmingCharacters(in: .whitespaces).data(using: .utf8),
            let wire = try? JSONDecoder().decode(Wire.self, from: data)
        else { return nil }
        switch wire.step {
        case "open":
            guard let text = wire.url, let url = URL(string: text), ["https", "http"].contains(url.scheme ?? "")
            else { return nil }
            return .open(url)
        case "code": return .code
        case "device":
            guard let code = wire.code, !code.isEmpty else { return nil }
            return .device(code)
        case "done": return .done(version: wire.version ?? 0, id: wire.id, label: wire.label)
        case "error": return .error(wire.message ?? LoginStep.unfinished)
        default: return nil
        }
    }
}

/// Where the agent login sheet is (the mockup's `sheet.js`): Open Browser… → waiting → the code, when the agent asks
/// for one, or the one to enter there → done, or why it didn't finish. Claude and Codex also take an API key instead.
enum LoginStep: Equatable, Sendable {
    case start, key, waiting, code, done
    /// Waiting for the browser, where the person enters this code.
    case device(String)
    /// OpenCode: the providers it can use, to pick one.
    case providers
    /// OpenCode: the API key of this provider.
    case providerKey(OpenCodeProvider)
    case failed(String)

    static let unfinished = "The browser was closed before signing in."

    var isOver: Bool {
        switch self {
        case .done, .failed: true
        default: false
        }
    }
}

/// What a step change asks the driver to do outside the state.
enum LoginEffect: Equatable, Sendable {
    case openBrowser(URL)
    case finished(version: Int)
}

/// The sheet's steps as a pure state machine, so a fake process can walk it in tests.
struct LoginMachine: Equatable, Sendable {
    private(set) var step = LoginStep.start
    /// The last failure came from saving an API key: Try Again goes back to that key step, not the browser.
    private(set) var failedKeyStep: LoginStep?

    /// The person pressed Open Browser… (or Try Again).
    mutating func started() {
        failedKeyStep = nil
        step = .waiting
    }

    /// The step asks for an API key: the agent's own, or an OpenCode provider's.
    var asksForKey: Bool {
        switch step {
        case .key, .providerKey: true
        default: false
        }
    }

    /// The person sent the code: back to waiting until the CLI says how it went.
    mutating func sentCode() { if step == .code { step = .waiting } }

    mutating func useKey() { step = .key }
    mutating func useBrowser() { step = .start }
    mutating func chooseProvider() { step = .providers }
    mutating func pick(_ provider: OpenCodeProvider) { step = .providerKey(provider) }
    /// Try Again after a refused key: back to the step that asked for it.
    mutating func back(to keyStep: LoginStep) { step = keyStep }
    mutating func keySaved() { step = .done }
    mutating func failed(_ why: String) {
        failedKeyStep = asksForKey ? step : nil
        step = .failed(why)
    }

    /// A line from the CLI. Lines after the end are ignored.
    mutating func take(_ line: LoginLine) -> LoginEffect? {
        guard isWaiting else { return nil }
        switch line {
        case .open(let url): return .openBrowser(url)
        case .code:
            step = .code
            return nil
        case .device(let code):
            step = .device(code)
            return nil
        case .done(let version, _, _):
            step = .done
            return .finished(version: version)
        case .error(let message):
            step = .failed(message)
            return nil
        }
    }

    /// The CLI ended. Without a done or an error first, the login didn't finish.
    mutating func ended() {
        if isWaiting { step = .failed(LoginStep.unfinished) }
    }

    /// The CLI runs and the sheet waits on it, or on the person.
    private var isWaiting: Bool {
        switch step {
        case .waiting, .code, .device: true
        default: false
        }
    }
}

/// The CLI process the sheet drives; a fake in tests.
@MainActor
protocol LoginProcess: AnyObject {
    /// Starts it; `line` gets each line it prints, `ended` once when it is gone (or its output closed).
    func start(line: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor () -> Void)
        throws(LoginLaunchError)
    /// Writes to its stdin.
    func send(_ text: String)
    /// Stops it, if it still runs.
    func stop()
}

/// Why the login couldn't start: said on the sheet's error step.
enum LoginLaunchError: Error, Equatable {
    case noBinary
    case notConnected
    case cantStart(String)

    var message: String {
        switch self {
        case .noBinary:
            "This build of Ainkrad doesn't carry its ainkrad command. Use an API key instead."
        case .notConnected: "This Mac isn't connected to a Core."
        case .cantStart(let why): "The login couldn't start: \(why)"
        }
    }
}

/// `ainkrad login <agent> --json` as a child process, acting as this Mac: `AINKRAD_CLI_CONFIG` points to a temporary
/// 0600 file with Core's address and this Mac's token, removed when the process ends, whatever happens.
@MainActor
final class CLILoginProcess: LoginProcess {
    private let binary: URL
    private let agent: String
    private let connection: CLIConnection
    private let replacing: String?
    private var process: Process?
    private var input: FileHandle?
    private var config: URL?
    private var over = false
    private var ended: (@MainActor () -> Void)?

    init(binary: URL, agent: String, connection: CLIConnection, replacing: String? = nil) {
        self.replacing = replacing
        self.binary = binary
        self.agent = agent
        self.connection = connection
    }

    func start(line: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor () -> Void)
        throws(LoginLaunchError)
    {
        self.ended = ended
        let file = Self.folder.appending(path: "\(Self.configPrefix)\(UUID().uuidString).json")
        try? FileManager.default.createDirectory(
            at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(connection), Self.writePrivate(data, to: file) else {
            throw .cantStart("Unable to write its settings file.")
        }
        config = file
        let process = Process()
        process.executableURL = binary
        process.arguments = Self.arguments(agent: agent, replacing: replacing)
        var env = ProcessInfo.processInfo.environment
        env["AINKRAD_CLI_CONFIG"] = file.path
        env["PATH"] = Self.searchPath(env["PATH"] ?? "")
        process.environment = env
        let stdout = Pipe()
        let stdin = Pipe()
        process.standardOutput = stdout
        process.standardInput = stdin
        process.standardError = FileHandle.nullDevice
        let path = file.path
        process.terminationHandler = { [weak self] _ in
            // Off the main thread: the settings file goes at once. The flow ends when stdout is read to its end (below);
            // this is only the fallback for a child that keeps stdout open after the CLI is gone.
            try? FileManager.default.removeItem(atPath: path)
            Task { @MainActor in
                try? await Task.sleep(for: Self.exitFallback)
                self?.finish()
            }
        }
        do {
            try process.run()
        } catch {
            remove()
            throw .cantStart(error.localizedDescription)
        }
        self.process = process
        input = stdin.fileHandleForWriting
        // Writing a code after the CLI is gone must fail quietly, not end the app with SIGPIPE.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let reading = stdout.fileHandleForReading
        // Every line is handed over in order; the end of stdout (the CLI is done) ends the flow, after the last line.
        Task.detached { [weak self] in
            do {
                for try await text in reading.bytes.lines { await MainActor.run { line(text) } }
            } catch {}
            await self?.finish()
        }
    }

    func send(_ text: String) {
        try? input?.write(contentsOf: Data(text.utf8))
    }

    /// Cancel: closing stdin is how the CLI hears it, and it cleans up after itself (its capture folder, the agent it
    /// runs). Only if it is still running after `exitWait` is it terminated.
    func stop() {
        try? input?.close()
        input = nil
        finish()
        guard let process, process.isRunning else { return }
        Task {
            try? await Task.sleep(for: Self.exitWait)
            if process.isRunning { process.terminate() }
        }
    }

    /// The CLI's arguments: `login <agent> --json`, and `--account <id>` for the account a Log In Again replaces.
    nonisolated static func arguments(agent: String, replacing: String?) -> [String] {
        ["login", agent, "--json"] + (replacing.map { ["--account", $0] } ?? [])
    }

    /// How long a cancelled CLI gets to exit on its own.
    static let exitWait: Duration = .milliseconds(1500)
    /// How long after the CLI exits the flow ends anyway, if its stdout never closes.
    nonisolated static let exitFallback: Duration = .seconds(3)

    /// Where the settings files go: a folder of their own, so sweeping it never lists the whole temporary folder (that
    /// one can hold 200,000 files: listing it took 1.7 s, on the main thread, at every launch and every quit).
    nonisolated static let folder = FileManager.default.temporaryDirectory.appending(
        path: "ainkrad-login", directoryHint: .isDirectory)
    /// The settings files' names: `ainkrad-login-<uuid>.json`.
    nonisolated static let configPrefix = "ainkrad-login-"

    /// Writes `data` to a new file only this user can read, private from its first byte (`O_EXCL`, `0600`); false when
    /// it couldn't (the name exists, or no room).
    nonisolated static func writePrivate(_ data: Data, to file: URL) -> Bool {
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            return true
        } catch {
            try? FileManager.default.removeItem(at: file)
            return false
        }
    }

    /// Once per Mac: settings files an older build left in the temporary folder itself (before they had their own),
    /// matched by name only (`glob`, no Foundation listing of the 200,000 files) and at most `cap` of them. Off the main
    /// thread at launch.
    nonisolated static func sweepOldPlaceOnce(
        in folder: URL = FileManager.default.temporaryDirectory, defaults: UserDefaults = .standard, cap: Int = 100
    ) {
        let key = "mac.login.oldPlaceSwept"
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        var found = glob_t()
        defer { globfree(&found) }
        let pattern = folder.appending(path: "\(configPrefix)*.json").path
        guard glob(pattern, GLOB_NOSORT, nil, &found) == 0 else { return }
        for i in 0..<min(Int(found.gl_pathc), cap) {
            guard let path = found.gl_pathv[i] else { continue }
            try? FileManager.default.removeItem(atPath: String(cString: path))
        }
    }

    /// At launch and quit: removes settings files a crash or a quit left behind.
    nonisolated static func sweepLeftovers(in folder: URL = folder) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(configPrefix) && name.hasSuffix(".json") {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    private func finish() {
        remove()
        guard !over else { return }
        over = true
        ended?()
    }

    private func remove() {
        if let config { try? FileManager.default.removeItem(at: config) }
        config = nil
    }

    /// Where `ainkrad` is. A release build uses only its own helper (`Contents/Helpers/ainkrad`, which `ak mac release`
    /// puts there). A debug build also takes the repo's dev build, then an absolute
    /// PATH entry or a usual install place; relative PATH entries are never used.
    static func findBinary(
        bundle: URL = Bundle.main.bundleURL, path: String = ProcessInfo.processInfo.environment["PATH"] ?? "",
        devBuild: URL? = devBuild, exists: (URL) -> Bool = { FileManager.default.isExecutableFile(atPath: $0.path) }
    ) -> URL? {
        var places = [bundle.appending(path: "Contents/Helpers/ainkrad")]
        #if DEBUG
        if let devBuild { places.append(devBuild) }
        // An app opened from Finder gets a short PATH: the usual install places are looked at too.
        let dirs = path.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        places += (dirs + ["/usr/local/bin", "/opt/homebrew/bin"]).map {
            URL(fileURLWithPath: $0).appending(path: "ainkrad")
        }
        #endif
        return places.first(where: exists)
    }

    /// `PATH` for the login, which starts the agent's own command: an app opened from Finder or `open` gets launchd's
    /// short PATH, so the usual install places of agents (their installers, Homebrew) are added after it.
    static func searchPath(_ inherited: String, home: String = NSHomeDirectory()) -> String {
        var dirs = inherited.split(separator: ":").map(String.init)
        for dir in ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] where !dirs.contains(dir) {
            dirs.append(dir)
        }
        return dirs.joined(separator: ":")
    }

    /// The repo's own build of the CLI, found from where this file was compiled.
    static var devBuild: URL? {
        #if DEBUG
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }  // …/apps/mac/Sources/Features/Settings/LoginDriver.swift
        return url.appending(path: "config/rust/target/debug/ainkrad")
        #else
        return nil
        #endif
    }
}
