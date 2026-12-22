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

    /// What installs a new Core on a Linux server: the release's installer, then Core's own install. Core runs on
    /// Linux only (systemd, apt, Postgres and Caddy), so the guide has no other place.
    static let installCommands = [
        "curl -fsSL https://github.com/AinkradHQ/Ainkrad/releases/latest/download/install.sh | sh",
        "sudo ~/.ainkrad/bin/ainkrad core install --domain core.example.com",
    ]

    /// The machine step: the line that joins one, then the machine once it joined.
    struct Machine: Equatable, Sendable {
        let name: String
        let readyAgents: [String]
    }

    @ObservationIgnored private let account: CoreAccount
    private(set) var page: Page = .connect
    /// Set while the person moves back, so the page slides in from the other side.
    private(set) var back = false
    var linkText = "" { didSet { if linkText != oldValue { problem = nil } } }
    var address = "" { didSet { if address != oldValue { problem = nil } } }
    var code = "" { didSet { if code != oldValue { problem = nil } } }
    /// Cores announcing themselves on this network, and the one picked (the code page asks for its code).
    private(set) var nearby: [NearbyCore] = []
    private(set) var picked: NearbyCore?
    /// A pairing link found on the clipboard: offered on the first page, used at once on the guide's pair step.
    private(set) var copied: PairingLink?
    /// What went wrong with the last Connect, in words.
    private(set) var problem: SetupProblem?
    private(set) var connecting = false
    private(set) var connected = false
    /// The first-machine step's join line, and the machine once it joined.
    private(set) var joinLine: String?
    private(set) var joined: Machine?
    /// Core couldn't make a join code: the step says so and stays skippable.
    private(set) var joinFailed = false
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
            let known = Set(try await connection.call { try await $0.listRunners().ok.body.json }.map(\.id))
            joinLine = try await connection.call {
                try await $0.createPairCode(body: .json(.init(kind: .runner))).ok.body.json.install
            }
            // ponytail: polls; follow `runner.online` on the event stream once Home keeps one open (E2-4).
            while joined == nil {
                try await Task.sleep(for: interval)
                guard let runners = try? await connection.call({ try await $0.listRunners().ok.body.json }) else {
                    continue
                }
                if let new = runners.first(where: { !known.contains($0.id) }) {
                    joined = Machine(name: new.name, readyAgents: new.agents.filter(\.ready).map(\.name))
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if joinLine == nil { joinFailed = true }
        }
    }

    func finish() { finished = true }

    /// This Mac left its Core (Settings → Disconnect this Mac… or Forget This Core…): setup starts again from its first
    /// page.
    func startOver() {
        finished = false
        connected = false
        connecting = false
        problem = nil
        code = ""
        linkText = ""
        joinLine = nil
        joined = nil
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
            if parts.contains("joined") { joined = Machine(name: "linux-box", readyAgents: ["Claude Code", "Codex"]) }
        }
    }
}
#endif
