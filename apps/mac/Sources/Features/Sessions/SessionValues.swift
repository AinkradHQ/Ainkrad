import AinkradKit
import AinkradUI
import Foundation

/// The side panel's tabs.
enum SidePanel: String, CaseIterable, Sendable {
    case changes, plan, files, terminal, usage

    /// The tab the side panel opens on: never the terminal, so looking starts no shell.
    static func opening(planWaits: Bool) -> SidePanel { planWaits ? .plan : .changes }

    var title: String {
        switch self {
        case .changes: "Changes"
        case .plan: "Plan"
        case .files: "Files"
        case .terminal: "Terminal"
        case .usage: "Usage"
        }
    }
}

/// A session's changes against its base branch, from its machine.
enum Changes: Equatable {
    case loaded([File])
    case failed(String)

    struct File: Equatable, Identifiable {
        let path: String
        /// added, modified, deleted or renamed.
        let status: String
        let patch: String
        /// The repo it is in, by name; only across repos.
        var repo: String? = nil

        /// Two repos can each change a README.md: the repo keeps their rows apart.
        var id: String { "\(repo ?? "")/\(path)" }
    }

    /// The files under their repo, repos in the order the diff gave them, when they span more than one repo; else one
    /// group with no repo, as before.
    static func byRepo(_ files: [File]) -> [(repo: String?, files: [File])] {
        var order: [String] = []
        for repo in files.compactMap(\.repo) where !order.contains(repo) { order.append(repo) }
        guard order.count > 1 else { return [(nil, files)] }
        let groups: [(repo: String?, files: [File])] = order.map { repo in (repo, files.filter { $0.repo == repo }) }
        let loose = files.filter { $0.repo == nil }
        return loose.isEmpty ? groups : groups + [(nil, loose)]
    }
}

/// A message for a session that its agent hasn't picked up yet: sent and on its way, or queued here until the
/// session can take it.
struct PendingMessage: Equatable {
    let text: String
    /// What a queued one still has to send. Once sent only `names` stay, never the bytes.
    var attachments: [Attachment] = []
    /// The names of the images and files it carries, for its bubble and for Try Again.
    var names: [String] = []
    var pasted = PastedText()
    var queued = false
    var sentAt = Date.now
}

extension Session {
    /// What it has used, as a row says it: "12.4k tokens · $0.18"; nil before it used any. Without the cost for a
    /// session on a subscription (`CoreStores.onPlan`).
    func usageLine(cost withCost: Bool) -> String? {
        let tokens = usage.input + usage.output
        guard tokens > 0 else { return nil }
        let count = Self.count(tokens)
        let cost = withCost ? usage.costUsd.map { " · " + $0.formatted(.currency(code: "USD")) } ?? "" : ""
        return "\(count) tokens\(cost)"
    }

    /// The Usage tab's one count, the same a row says, and a sentence on what it is made of; nil before a turn ended.
    /// Three raw counts meant little to a person (2027-01-01 walk).
    var tokenWords: (total: String, note: String)? {
        guard usage.input + usage.output > 0 else { return nil }
        let cached = usage.cached ?? 0
        let note =
            cached > 0
            ? "Plus \(Self.count(cached)) through the prompt cache, mostly re-read at a lower price."
            : "\(Self.count(usage.input)) read, \(Self.count(usage.output)) written."
        return (Self.count(usage.input + usage.output), note)
    }

    /// "63", "18.1k", "2.2M".
    private static func count(_ tokens: Int) -> String {
        guard tokens >= 1000 else { return "\(tokens)" }
        // From here "k" would round up to "1,000.0k".
        let million = tokens >= 999_950
        let value = Double(tokens) / (million ? 1_000_000 : 1000)
        return value.formatted(.number.precision(.fractionLength(1))) + (million ? "M" : "k")
    }

    /// Core takes a new message now: it waits for one, or was interrupted.
    var takesPrompt: Bool { state == .waiting || state == .interrupted }
    /// Its branch can go up as a pull request: the agent isn't in the middle of a step.
    var canOpenPullRequest: Bool { takesPrompt || state.isOver }
    /// Its files can be put back: the agent isn't working on them.
    var canRewind: Bool { !state.isBusy }
    /// The pull request opened from one of its branches, if there is one.
    func pullRequest(_ branch: String?) -> URL? {
        (branches ?? []).first { $0.name == branch }?.prUrl.flatMap(URL.init(string:))
    }
    /// A name for changes the agent made without a branch, the way a developer would write it: a type from the
    /// title's words (`fix/`, `docs/`, `test/`, else `feat/`) and the title as a slug.
    var suggestedBranch: String {
        let words = title.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
        let type =
            if words.contains(where: { ["fix", "bug", "broken", "crash", "error"].contains($0) }) {
                "fix"
            } else if words.contains(where: { ["readme", "docs", "doc", "documentation", "md"].contains($0) }) {
                "docs"
            } else if words.contains(where: { ["test", "tests"].contains($0) }) {
                "test"
            } else {
                "feat"
            }
        let slug = words.prefix(6).joined(separator: "-")
        return "\(type)/\(slug.isEmpty ? "change" : String(slug.prefix(48)))"
    }
}

extension CoreStores {
    /// How many more sessions these machines can run now, like "2 of 4 free"; nil when none has said how many it
    /// runs.
    func slots(of runners: [Runner]) -> String? {
        let total = runners.compactMap(\.slots).reduce(0, +)
        guard total > 0 else { return nil }
        // A Ready session gives its slot up when another needs it: only running ones count.
        let ids = Set(runners.map(\.id))
        let busy = sessions.records.filter { ids.contains($0.runnerId) && $0.state.isBusy }.count
        return busy >= total ? "all \(total) busy, it waits" : "\(total - busy) of \(total) free"
    }

    /// It runs on a subscription (a plan, not billed per token): what the agent reports as cost is only what the API
    /// would have charged, so it isn't shown as money spent (2026-12-25 walk).
    func onPlan(_ session: Session) -> Bool {
        session.loginId.flatMap { logins[$0] }?.kind == .subscription
    }

    /// The modes a session's agent offers: from the session once it has said, else from its machine.
    func modes(of session: Session, _ timeline: SessionTimeline?) -> [MenuChoice] {
        timeline?.setting("mode")?.options.map { MenuChoice(id: $0.value, name: $0.name, note: $0.description) }
            ?? (agentInfo(session)?.modes ?? []).map { MenuChoice(id: $0.id, name: $0.name) }
    }

    /// What the session's machine says about its agent: its name, modes and models.
    func agentInfo(_ session: Session) -> Components.Schemas.AgentInfo? {
        runners[session.runnerId]?.agents.first { $0.id == session.agent }
    }

    /// The agent's name as its machine gives it ("Claude Code"), or its id. The one name used everywhere: the
    /// window, the bell and the running menu.
    func agentName(_ session: Session) -> String {
        agentInfo(session)?.name ?? session.agent.capitalized
    }
}

extension SessionTimeline.ContextUsage {
    /// How full the context is, as the footer and the side panel say it: "42%".
    var percent: String { "\(Int((fraction * 100).rounded()))%" }
    /// Nearly full: its meter turns to the caution tone.
    var nearlyFull: Bool { fraction >= CoreMeter.nearlyFull }
}
