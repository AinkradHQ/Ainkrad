import AinkradKit
import Foundation
import Observation

/// First launch, as the approved mockup (`Designs/rebuild/setup/index.html`): connect to a Core with its pairing link
/// (or its address and a code), or follow the guide to set one up, then add a first machine. The card shows on the
/// desktop until this Mac is paired and the machine step is done or skipped.
@MainActor @Observable
final class SetupModel {
    enum Page: String, CaseIterable, Sendable {
        case link, manual, whereItRuns, install, pair, firstMachine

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

    /// Where a new Core can run, with the commands that install it there.
    enum Place: String, CaseIterable, Identifiable, Sendable {
        case linux, mac, docker
        var id: Self { self }
    }

    /// The machine step: the line that joins one, then the machine once it joined.
    struct Machine: Equatable, Sendable {
        let name: String
        let readyAgents: [String]
    }

    @ObservationIgnored private let account: CoreAccount
    private(set) var page: Page = .link
    /// Set while the person moves back, so the page slides in from the other side.
    private(set) var back = false
    var linkText = "" { didSet { if linkText != oldValue { problem = nil } } }
    var address = "" { didSet { if address != oldValue { problem = nil } } }
    var code = "" { didSet { if code != oldValue { problem = nil } } }
    var place: Place = .linux
    /// What went wrong with the last Connect, in words.
    private(set) var problem: Problem?
    private(set) var connecting = false
    private(set) var connected = false
    /// The first-machine step's join line, and the machine once it joined.
    private(set) var joinLine: String?
    private(set) var joined: Machine?
    /// Core couldn't make a join code: the step says so and stays skippable.
    private(set) var joinFailed = false
    /// The machine step is done or skipped: the card goes away.
    private(set) var finished = false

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
        return page == .manual ? !address.isEmpty && !code.isEmpty : link != nil
    }

    func go(_ page: Page) {
        back = (Page.allCases.firstIndex(of: page) ?? 0) < (Page.allCases.firstIndex(of: self.page) ?? 0)
        problem = nil
        self.page = page
    }

    /// An `ainkrad://pair` link opened from elsewhere: it fills the link field.
    func open(_ url: URL) {
        guard account.connection == nil, (try? PairingLink(url.absoluteString)) != nil else { return }
        linkText = url.absoluteString
        if page != .pair { go(.link) }
    }

    /// Connect: checks the Core, claims the code, keeps the token, then moves on to the machine step.
    func connect() async {
        let endpoint: CoreEndpoint
        let code: String
        do {
            if page == .manual {
                endpoint = try CoreEndpoint(typed: address)
                code = self.code.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                let link = try PairingLink(linkText)
                (endpoint, code) = (link.endpoint, link.code)
            }
        } catch {
            problem = Problem(error)
            return
        }
        connecting = true
        defer { connecting = false }
        do {
            try await account.pair(endpoint, code: code)
        } catch {
            problem = Problem(error, endpoint: endpoint)
            return
        }
        connected = true
        try? await Task.sleep(for: .milliseconds(650))
        connected = false
        go(.firstMachine)
    }

    /// The machine step: makes a join code, then watches for a new machine until one joins or the step ends.
    func watchForMachine() async {
        guard let connection = account.connection else { return }
        do {
            joinLine = try await connection.call {
                try await $0.createPairCode(body: .json(.init(kind: .runner))).ok.body.json.install
            }
            let known = Set(try await connection.call { try await $0.listRunners().ok.body.json }.map(\.id))
            // ponytail: polls every 2 s; follow `runner.online` on the event stream once Home keeps one open (E2-4).
            while !Task.isCancelled, joined == nil {
                try await Task.sleep(for: .seconds(2))
                let runners = try await connection.call { try await $0.listRunners().ok.body.json }
                if let new = runners.first(where: { !known.contains($0.id) }) {
                    joined = Machine(name: new.name, readyAgents: new.agents.filter(\.ready).map(\.name))
                }
            }
        } catch {
            if joinLine == nil { joinFailed = true }
        }
    }

    func finish() { finished = true }
}

/// Why Connect didn't work, in words the person can act on.
struct Problem: Equatable, Sendable {
    let title: String
    let text: String
    /// A warning (amber) rather than an error (red): nothing is wrong with what they typed.
    var warning = false

    init(title: String, text: String, warning: Bool = false) {
        self.title = title
        self.text = text
        self.warning = warning
    }

    init(_ error: any Error, endpoint: CoreEndpoint? = nil) {
        switch error {
        case PairingLink.Invalid.notALink:
            self.init(
                title: "That isn't a pairing link.", text: "It starts with ainkrad://pair. Copy it again from the Core."
            )
        case PairingLink.Invalid.endpoint(let invalid): self.init(invalid)
        case let invalid as CoreEndpoint.Invalid: self.init(invalid)
        case CoreError.invalid:
            self.init(
                title: "That code didn't work.",
                text: "A code works once, for 10 minutes. On the Core, run ainkrad-core pair for a new one.")
        case CoreError.unreachable:
            self.init(
                title: "Can't reach \(endpoint?.display ?? "the Core").",
                text: "Check the address, and that the Core is running and this Mac can reach it.")
        case CoreError.incompatible(let api) where api > CoreConnection.supportedAPI:
            self.init(
                title: "This app is too old for the Core.", text: "Update Ainkrad, then connect again.", warning: true)
        case CoreError.incompatible:
            self.init(
                title: "This Core is too old for the app.",
                text: "Update it on the Core, then connect again.", warning: true)
        case CoreError.rateLimited:
            self.init(title: "Too many tries.", text: "Wait a minute, then try again.", warning: true)
        default:
            self.init(title: "That didn't work.", text: "Something unexpected went wrong. Try again.")
        }
    }

    private init(_ invalid: CoreEndpoint.Invalid) {
        switch invalid {
        case .insecure:
            self.init(title: "Use an https address.", text: "Plain http only works for a Core on this Mac.")
        case .notAURL, .unsupportedScheme:
            self.init(
                title: "That isn't a Core address.", text: "It looks like core.example.com or core.example.com:7420.")
        }
    }
}

#if DEBUG
extension SetupModel {
    /// For `-setupPage`: a page with made-up data, and a problem or a joined machine when asked.
    func preview(_ spec: String) {
        let parts = spec.split(separator: ",").map(String.init)
        page = Page(rawValue: parts.first ?? "") ?? .link
        linkText = page == .manual ? "" : "ainkrad://pair?core=https://home-core.local:7420&code=K7QF-2M9X"
        address = "home-core.local:7420"
        code = "K7QF-2M9X"
        if parts.contains("error") {
            problem = Problem(CoreError.invalid(message: "", fields: [:]))
        } else if parts.contains("warning") {
            problem = Problem(CoreError.incompatible(coreAPI: 0))
        }
        if page == .firstMachine {
            connected = false
            joinLine = "curl -fsSL https://home-core.local:7420/j/R4WD-8KTZ | sh"
            if parts.contains("joined") { joined = Machine(name: "linux-box", readyAgents: ["Claude Code", "Codex"]) }
        }
    }
}
#endif
