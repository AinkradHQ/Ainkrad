import AinkradKit
import Foundation
import Observation

/// First launch, as the approved mockup (`Designs/rebuild/setup/index.html`, v2): connect to a Core (a copied link, a Core
/// on this network and its code, a pasted link, or its address and code), or follow the guide to set one up, then add a
/// first machine. The card shows until this Mac is paired and the machine step is done or skipped.
@MainActor @Observable
final class SetupModel {
    enum Page: String, CaseIterable, Sendable {
        case connect, code, manual, whereItRuns, install, pair, firstMachine

        /// The guide's step, from 0, for its stepper; nil outside the guide.
        var guideStep: Int? {
            switch self {
            case .whereItRuns: 0
            case .install: 1
            case .pair: 2
            default: nil
            }
        }
    }

    /// What installs a new Core on a Linux server: the release's installer puts the ainkrad command on PATH, then
    /// runs Core's install. Core runs on Linux only (systemd, apt, Postgres and Caddy), so the guide has no other place.
    static let installCommand = "curl -fsSL https://ainkrad.io/install | sh"

    /// A machine that joined during the machine step.
    struct Machine: Equatable, Sendable, Identifiable {
        let id: String
        let name: String
        var readyAgents: [String]
        /// The one-click way it came through: that choice isn't offered again. Nil for another computer.
        let kind: Adding?
    }

    @ObservationIgnored private let account: CoreAccount
    private(set) var page: Page = .connect
    /// Set while the person moves back, so the page slides in from the other side.
    private(set) var back = false
    var linkText = "" { didSet { if linkText != oldValue { problem = nil } } }
    var address = "" { didSet { if address != oldValue { problem = nil } } }
    var code = "" {
        didSet {
            let shaped = Self.shaped(code)
            if code != shaped { code = shaped }
            if code != oldValue { problem = nil }
        }
    }

    /// A pairing code the way Core writes it, `XXXX-XXXX`: capitals and digits, eight at most. The field took any
    /// length and Core answered "wrong code" (2027-01-02 walk).
    static func shaped(_ typed: String) -> String {
        let kept = String(typed.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(8))
        return kept.count > 4 ? "\(kept.prefix(4))-\(kept.dropFirst(4))" : kept
    }
    /// Cores announcing themselves on this network, and the one picked (the code page asks for its code).
    private(set) var nearby: [NearbyCore] = []
    private(set) var picked: NearbyCore?
    /// A pairing link found on the clipboard: offered on the first page, used at once on the guide's pair step.
    private(set) var copied: PairingLink?
    /// What went wrong with the last Connect, in words.
    private(set) var problem: SetupProblem?
    private(set) var connecting = false
    private(set) var connected = false
    /// The machine step's join line, and the machines that joined so far.
    private(set) var joinLine: String?
    private(set) var joined: [Machine] = []
    /// Core couldn't make a join code: the step says so and stays skippable.
    private(set) var joinFailed = false
    /// The join code behind `joinLine`: This Mac uses it (a code works once, so a new one follows a failure).
    private var joinCode: String?
    /// The server Core runs on can join with one click (`ainkrad core install` set it up).
    private(set) var serverAvailable = false
    /// Which machine is being added, what it says right now, and why the last try failed.
    private(set) var adding: Adding?
    private(set) var addStatus: String?
    private(set) var addProblem: String?
    @ObservationIgnored private let macJoin = MacJoin()
    /// Counts tries, so a late answer from an earlier one changes nothing.
    @ObservationIgnored private var attempt = 0

    /// How long a machine gets to come online after its join before the card says it didn't.
    static let joinLimit = Duration.seconds(90)

    /// The one-click ways to add the first machine.
    enum Adding: Equatable, Sendable { case thisMac, server }
    /// The machine step is done or skipped: the card goes away.
    private(set) var finished = false
    /// A `-setupPage` preview: made-up data, so the network and the clipboard are left alone.
    @ObservationIgnored private var previewing = false

    init(account: CoreAccount) {
        self.account = account
    }

    /// The card shows until this Mac is paired and the machine step is behind it.
    var visible: Bool {
        account.restored && !finished && (account.connection == nil || connected || page == .firstMachine)
    }

    /// The pasted link, once it reads as one.
    var link: PairingLink? { try? PairingLink(linkText) }

    var canConnect: Bool {
        guard !connecting else { return false }
        switch page {
        case .manual: return !address.isEmpty && !code.isEmpty
        case .code: return !code.isEmpty
        default: return link != nil
        }
    }

    func go(_ page: Page) {
        back = (Page.allCases.firstIndex(of: page) ?? 0) < (Page.allCases.firstIndex(of: self.page) ?? 0)
        problem = nil
        if page == .connect { picked = nil }
        self.page = page
        // The guide's last step connects with a link as soon as there is one, even one copied on an earlier step.
        if page == .pair, let copied { Task { await connect(copied) } }
    }

    /// A Core from the network: only its code is left to ask.
    func pick(_ core: NearbyCore) {
        picked = core
        go(.code)
    }

    /// An `ainkrad://pair` link opened from elsewhere: it fills the link field.
    func open(_ url: URL) {
        guard account.connection == nil, (try? PairingLink(url.absoluteString)) != nil else { return }
        linkText = url.absoluteString
        if page != .pair { go(.connect) }
    }

    /// Connect: checks the Core, claims the code, keeps the token, then moves on to the machine step. `link` is a
    /// copied link; without one, the page's own fields are used.
    func connect(_ link: PairingLink? = nil) async {
        guard !connecting else { return }
        let endpoint: CoreEndpoint
        let code: String
        do {
            if let link {
                (endpoint, code) = (link.endpoint, link.code)
            } else if page == .manual || page == .code {
                endpoint = try picked?.endpoint ?? CoreEndpoint(typed: address)
                code = self.code.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                let link = try PairingLink(linkText)
                (endpoint, code) = (link.endpoint, link.code)
            }
        } catch {
            problem = SetupProblem(error)
            return
        }
        problem = nil
        connecting = true
        defer { connecting = false }
        do {
            try await account.pair(endpoint, code: code)
        } catch {
            problem = SetupProblem(error, endpoint: endpoint)
            return
        }
        connected = true
        // A Core that already has a machine online needs no first one: the guide ends here.
        let online = try? await account.connection?.call { try await $0.listRunners().ok.body.json }
            .contains(where: \.online)
        try? await Task.sleep(for: .milliseconds(1100))
        connected = false
        if online == true { finish() } else { go(.firstMachine) }
    }

    /// The clipboard changed: a pairing link on it is offered, and on the guide's pair step it connects by itself.
    func noticed(clipboard text: String?) {
        guard let text, let link = try? PairingLink(text.trimmingCharacters(in: .whitespacesAndNewlines)),
            link != copied
        else { return }
        copied = link
        if page == .pair { Task { await connect(link) } }
    }

    /// Cores on this network, while the card shows.
    func watchNearby() async {
        guard !previewing else { return }
        for await cores in CoreDiscovery.browse() { nearby = cores }
    }

    /// A pairing link copied anywhere, while the card shows (see `Clipboard`).
    func watchClipboard() async {
        guard !previewing else { return }
        for await text in Clipboard.links() { noticed(clipboard: text) }
    }

    /// The machine step: notes the machines already there, makes a join code, then watches until a new one joins or the
    /// step ends. A failed check (a blip on the network) is tried again on the next round.
    func watchForMachine(every interval: Duration = .seconds(2)) async {
        guard let connection = account.connection else { return }
        do {
            // Online ones only: a machine joined before whose service was down counts once it comes back.
            var seen = Set(
                try await connection.call { try await $0.listRunners().ok.body.json }.filter(\.online).map(\.id))
            try await newJoinCode()
            serverAvailable =
                (try? await connection.call { try await $0.getRunnerHere().ok.body.json.available }) ?? false
            // Until the step ends (the task is cancelled with the page): more than one machine can join.
            // ponytail: polls; follow `runner.online` on the event stream once Home keeps one open (E2-4).
            while true {
                try await Task.sleep(for: interval)
                guard let runners = try? await connection.call({ try await $0.listRunners().ok.body.json }) else {
                    continue
                }
                for new in runners where new.online && !seen.contains(new.id) {
                    seen.insert(new.id)
                    joinedOne(new)
                }
                // A machine links before it checks its agents: its ready ones come in on later rounds.
                for runner in runners {
                    guard let index = joined.firstIndex(where: { $0.id == runner.id }) else { continue }
                    let ready = runner.agents.filter(\.ready).map(\.name)
                    if joined[index].readyAgents != ready { joined[index].readyAgents = ready }
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if joinLine == nil { joinFailed = true }
        }
    }

    /// A machine came online: it ends the try that was waiting for it, and the code it may have used is replaced.
    private func joinedOne(_ runner: Runner) {
        let agents = runner.agents.filter(\.ready).map(\.name)
        joined.append(Machine(id: runner.id, name: runner.name, readyAgents: agents, kind: adding))
        attempt += 1
        adding = nil
        addStatus = nil
        addProblem = nil
        Task { try? await newJoinCode() }
    }

    /// What the art and the map call the joined machines: the name of one, or how many.
    var joinedTitle: String? {
        switch joined.count {
        case 0: nil
        case 1: joined[0].name
        case let count: "\(count) machines"
        }
    }

    /// The ways still offered: the Core's server only when it was installed for it, and neither once it joined.
    var choices: [Adding] {
        (serverAvailable ? [.thisMac, .server] : [.thisMac]).filter { kind in !joined.contains { $0.kind == kind } }
    }

    /// Nothing is joining, and This Mac has a code ready (the server's comes from Core).
    func canAdd(_ kind: Adding) -> Bool { adding == nil && (kind == .server || joinCode != nil) }

    func add(_ kind: Adding) async {
        switch kind {
        case .thisMac: await addThisMac()
        case .server: await addServer()
        }
    }

    /// A fresh machine code, and the line for another computer that uses it.
    private func newJoinCode() async throws {
        guard let connection = account.connection else { return }
        let made = try await connection.call {
            try await $0.createPairCode(body: .json(.init(kind: .runner))).ok.body.json
        }
        joinCode = made.code
        joinLine = made.install
    }

    /// This Mac: the app runs the join itself; its lines show as the status. A failure says why and makes a new code.
    private func addThisMac() async {
        guard adding == nil, let code = joinCode, let connection = account.connection else { return }
        let core = await connection.endpoint.url
        guard adding == nil else { return }
        let attempt = begin(.thisMac, status: "Starting…")
        joinCode = nil
        let started = macJoin.start(
            url: core.appending(path: "j/\(code)"),
            line: { [weak self] in self?.addStatus = $0 },
            ended: { [weak self] ok, last in
                guard let self, self.attempt == attempt else { return }
                if ok {
                    Task {
                        await self.expectMachine(attempt, else: "This Mac joined but didn’t come online. Try again.")
                    }
                } else {
                    // The installer's own words, without its `error:` tag: the notice already says it failed.
                    self.failed(last.map { String($0.trimmingPrefix("error: ")) } ?? "The join stopped.")
                }
            })
        if !started { failed("Couldn’t start the join on this Mac.") }
    }

    /// The Core's server: Core asks its server's join service; the machine shows up like any other.
    private func addServer() async {
        guard adding == nil, let connection = account.connection else { return }
        let attempt = begin(.server, status: "Asking the server to join…")
        do {
            _ = try await connection.call { try await $0.joinRunnerHere().accepted }
        } catch {
            if self.attempt == attempt {
                failed("The server couldn’t be asked to join. Try again, or add it with the command.")
            }
            return
        }
        guard self.attempt == attempt else { return }
        addStatus = "The server is joining…"
        await expectMachine(
            attempt, else: "The server didn’t join. On the server, check: journalctl -u ainkrad-machine-join")
    }

    /// A new try: the one before it, if still waiting, no longer counts.
    private func begin(_ kind: Adding, status: String) -> Int {
        attempt += 1
        adding = kind
        addStatus = status
        addProblem = nil
        return attempt
    }

    /// The machine joins out of sight (on the server, or as a service here): one that never comes online must not
    /// leave the card waiting. `watchForMachine` ends the try when it does.
    private func expectMachine(_ attempt: Int, else why: String) async {
        try? await Task.sleep(for: Self.joinLimit)
        if self.attempt == attempt, adding != nil { failed(why) }
    }

    private func failed(_ why: String) {
        adding = nil
        addStatus = nil
        addProblem = why
        // A code works once: This Mac needs a new one, and so does the line for another computer.
        Task {
            do { try await newJoinCode() } catch { joinFailed = true }
        }
    }

    /// Done or skipped. A join still running stops first, so it can't report a failure after the step is gone.
    func finish() {
        stopAdding()
        finished = true
    }

    private func stopAdding() {
        attempt += 1
        adding = nil
        macJoin.stop()
    }

    /// This Mac left its Core (Settings → Disconnect this Mac… or Forget This Core…): setup starts again from its first
    /// page.
    func startOver() {
        stopAdding()
        finished = false
        connected = false
        connecting = false
        problem = nil
        code = ""
        linkText = ""
        joinLine = nil
        joinCode = nil
        joined = []
        adding = nil
        addStatus = nil
        addProblem = nil
        serverAvailable = false
        back = false
        page = .connect
    }
}

#if DEBUG
extension SetupModel {
    /// For `-setupPage`: a page with made-up data, and a problem or a joined machine when asked.
    func preview(_ spec: String) {
        let parts = spec.split(separator: ",").map(String.init)
        previewing = true
        page = Page(rawValue: parts.first ?? "") ?? .connect
        let link = "ainkrad://pair?core=https://home-core.local:7420&code=K7QF-2M9X"
        nearby = [
            NearbyCore(name: "home-core", endpoint: try! CoreEndpoint("https://home-core.local:7420")),
            NearbyCore(name: "studio", endpoint: try! CoreEndpoint("https://studio.local:7420")),
        ]
        if parts.contains("copied") || parts.contains("connecting") { copied = try? PairingLink(link) }
        if page == .code { picked = nearby.first }
        address = "home-core.local:7420"
        code = "K7QF-2M9X"
        if parts.contains("error") {
            problem = SetupProblem(CoreError.invalid(message: "", fields: [:]))
        } else if parts.contains("warning") {
            problem = SetupProblem(CoreError.incompatible(coreAPI: 0))
        }
        if parts.contains("connecting") { connecting = true }
        if parts.contains("connected") { connected = true }
        if page == .firstMachine {
            connected = false
            joinLine = "curl -fsSL https://home-core.local:7420/j/R4WD-8KTZ | sh"
            joinCode = "R4WD-8KTZ"
            serverAvailable = true
            if parts.contains("adding") {
                adding = .thisMac
                addStatus = "Downloading ainkrad-macos-arm64.tar.gz..."
            }
            if parts.contains("failed") { addProblem = "Couldn't download ainkrad-macos-arm64.tar.gz." }
            if parts.contains("joined") {
                joined = [
                    Machine(id: "server", name: "linux-box", readyAgents: ["Claude Code", "Codex"], kind: .server)
                ]
            }
        }
    }
}
#endif
