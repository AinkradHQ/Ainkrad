import AinkradKit
import AinkradUI
import Foundation

typealias ProjectFacts = Components.Schemas.ProjectFacts
typealias RepoFacts = Components.Schemas.RepoFacts
typealias TimelineEvent = Components.Schemas.TimelineEvent

extension RepoFacts {
    /// Nobody pushed to it: GitHub answered and it has no branch. AI Sessions and terminals can't start there.
    var isEmpty: Bool { fetchState == .ok && branches.isEmpty && lastCommit == nil }
}

/// The project page's rail (Ahmed, 2026-12-12, the mockup's `rail()`): Overview, the project's AI Sessions, its branches
/// and pull requests, and the project's settings at the rail's foot. Later sections (tasks, sprints, docs…) join here
/// when they exist; none shows before.
enum ProjectSection: Int, CaseIterable, Sendable {
    case overview, sessions, branches, settings

    /// The pages at the rail's top; Settings sits at its foot.
    static let rail: [Self] = [.overview, .sessions, .branches]

    var title: String {
        switch self {
        case .overview: "Overview"
        case .sessions: "AI Sessions"
        case .branches: "Branches & Pull Requests"
        case .settings: "Project Settings"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .sessions: Route.sessions.symbol
        case .branches: "arrow.triangle.branch"
        case .settings: "gearshape"
        }
    }

    /// ⌘1, ⌘2, ⌘3, ⌘4.
    var key: Character { Character("\(rawValue + 1)") }

    /// The count on the rail, only when it asks for something: sessions waiting on you, stale branches to clean up.
    static func badge(_ section: Self, sessions: [Session], stale: Int) -> Int? {
        let count =
            switch section {
            case .overview, .settings: 0
            case .sessions: sessions.count { $0.archived != true && $0.needsYou }
            case .branches: stale
            }
        return count > 0 ? count : nil
    }
}

/// What "Start from here" points the new AI Session at (contracts: `POST /sessions` `focus`). It still gets every repo
/// of the project; the focus only tells the agent where to look first.
struct StartFocus: Hashable, Sendable {
    /// The repo by its short name; nil is the whole project.
    var repo: String?
    var branch: String?
    var pr: Int?

    static let project = StartFocus()

    /// "Atlas · all repos", "web · main", "PR #88 · web", "feat/cache · tiles".
    func label(_ project: Project) -> String {
        guard let repo else {
            let repos = project.repoList
            return repos.count == 1
                ? "\(project.name) · \(repos[0].defaultBranch ?? "default branch")" : "\(project.name) · all repos"
        }
        if let pr { return "PR #\(pr) · \(repo)" }
        if let branch { return "\(branch) · \(repo)" }
        let base = project.repoList.first { $0.name == repo }?.defaultBranch
        return base.map { "\(repo) · \($0)" } ?? repo
    }

    var symbol: String {
        if pr != nil { return "arrow.triangle.pull" }
        if branch != nil { return "arrow.triangle.branch" }
        return repo == nil ? Route.projects.symbol : "shippingbox"
    }

    var placeholder: String {
        if pr != nil { return "What should change here?" }
        if branch != nil { return "What should happen on this branch?" }
        return repo == nil ? "Start an AI Session here…" : "What should happen in this repo?"
    }

    /// The `POST /sessions` body: the project and agent, and the focus when there is one.
    func body(project: String, agent: String, runner: String?, prompt: String)
        -> Operations.CreateSession.Input.Body.JsonPayload
    {
        .init(
            projectId: project, agent: agent, prompt: prompt, runnerId: runner,
            focus: repo.map { .init(repo: $0, branch: branch, pr: pr) })
    }
}

/// A branch nobody has committed to for a month, that no AI Session uses: safe to offer for deletion.
struct StaleBranch: Hashable, Identifiable, Sendable {
    var id: String { "\(repo)/\(name)" }
    let repo: String
    let name: String
    let days: Int

    /// Every repo's stale branches, oldest first: older than `after` days (Settings → Projects → Stale after), never one a live AI Session has, never the
    /// repo's default branch, never one with an open pull request.
    static func all(_ facts: ProjectFacts?, project: Project, now: Date, after: Int = Prefs.staleDays.initial)
        -> [StaleBranch]
    {
        guard let facts else { return [] }
        let defaults = Dictionary(project.repoList.map { ($0.name, $0.defaultBranch) }, uniquingKeysWith: { a, _ in a })
        return facts.repos.filter { $0.fetchState == .ok }.flatMap { repo -> [StaleBranch] in
            // ponytail: a repo without a stored default branch guards "main"; Core refuses the real default anyway.
            let keep = (defaults[repo.repo] ?? nil) ?? "main"
            let open = Set(repo.openPullRequests.map(\.branch))
            return repo.branches.compactMap { branch in
                guard !branch.inSession, branch.name != keep, !open.contains(branch.name), let at = branch.lastCommitAt
                else { return nil }
                let days = Int(now.timeIntervalSince(at) / 86_400)
                return days > after ? StaleBranch(repo: repo.repo, name: branch.name, days: days) : nil
            }
        }
        .sorted { $0.days > $1.days }
    }
}

extension Session {
    /// The repos it made branches in, by short name, first made first.
    var repoNames: [String] {
        var seen: [String] = []
        for branch in branches ?? [] { if let repo = branch.repo, !seen.contains(repo) { seen.append(repo) } }
        return seen
    }

    /// Its pull requests: the repo and number from each branch's pull request address.
    var pullRequests: [(repo: String?, number: Int)] {
        (branches ?? []).compactMap { branch in
            guard let url = branch.prUrl, let number = Int(url.split(separator: "/").last ?? "") else { return nil }
            return (branch.repo, number)
        }
    }

    /// Where it worked, in a few words: "all repos" when it changed every repo of a project of several, else "tiles + web";
    /// nil when it changed none. Now's rows and the timeline's popover say it the same way.
    func reposWords(of repoCount: Int) -> String? {
        let repos = repoNames
        if repos.isEmpty { return nil }
        return repos.count == repoCount && repoCount > 1 ? "all repos" : repos.joined(separator: " + ")
    }

    /// It made `branch` in `repo` (a session from before repos names no repo: it matches any).
    func made(_ branch: String, in repo: String) -> Bool {
        (branches ?? []).contains { $0.name == branch && ($0.repo == nil || $0.repo == repo) }
    }
}

/// The project's health, from its AI Sessions and its facts (Ahmed, 2026-12-12, the mockup's Pulse): what wants a look,
/// each with one action, how busy the week was, and one line per repo. Never a gauge.
struct ProjectHealth: Equatable {
    enum Item: Equatable, Identifiable {
        case cantFetch(repo: String, reason: String)
        case waiting(session: String, title: String, since: Date)
        case review(repo: String, number: Int, title: String, branch: String, since: Date)
        case stale([StaleBranch])
        case failed(session: String, title: String, at: Date)

        var id: String {
            switch self {
            case .cantFetch(let repo, _): "fetch:\(repo)"
            case .waiting(let id, _, _): "ask:\(id)"
            case .review(let repo, let number, _, _, _): "pr:\(repo)#\(number)"
            case .stale: "stale"
            case .failed(let id, _, _): "failed:\(id)"
            }
        }
    }

    /// One repo in a line: "42 commits this month · 2 open pull requests", or why it can't be fetched.
    struct RepoLine: Equatable {
        let repo: String
        let text: String
        let ok: Bool
    }

    var items: [Item]
    let weekSessions: Int
    let weekCost: Double
    /// AI Sessions started on each of the last seven days, oldest first.
    let perDay: [Int]
    let repos: [RepoLine]

    /// A pull request waits for review after this long.
    static let reviewAfter: TimeInterval = 2 * 86_400

    /// `staleAfter` and `offerCleanup`: Settings → Projects → Stale branches; with cleanup off, stale branches are never
    /// suggested. `onPlan` sessions run on a subscription, so their API-priced cost isn't money spent (I4).
    init(
        project: Project, sessions all: [Session], facts: ProjectFacts?, now: Date, calendar: Calendar = .current,
        staleAfter: Int = Prefs.staleDays.initial, offerCleanup: Bool = Prefs.offerCleanup.initial,
        onPlan: (Session) -> Bool = { _ in false }
    ) {
        let sessions = all.filter { $0.archived != true }
        var items: [Item] = []
        for repo in facts?.repos ?? [] where repo.fetchState == .cantFetch {
            items.append(.cantFetch(repo: repo.repo, reason: repo.reason ?? "Core can't fetch it from GitHub."))
        }
        for s in sessions.filter({ $0.needsYou && $0.phase != .failed }).sorted(by: { $0.updatedAt < $1.updatedAt }) {
            items.append(.waiting(session: s.id, title: s.title, since: s.updatedAt))
        }
        let prs = (facts?.repos ?? []).flatMap { repo in repo.openPullRequests.map { (repo.repo, $0) } }
        for (repo, pr) in prs.sorted(by: { $0.1.createdAt < $1.1.createdAt })
        where !pr.draft && now.timeIntervalSince(pr.createdAt) > Self.reviewAfter {
            items.append(
                .review(repo: repo, number: pr.number, title: pr.title, branch: pr.branch, since: pr.createdAt))
        }
        let stale = StaleBranch.all(facts, project: project, now: now, after: staleAfter)
        if offerCleanup, !stale.isEmpty { items.append(.stale(stale)) }
        for s in sessions where s.phase == .failed && now.timeIntervalSince(s.updatedAt) < 7 * 86_400 {
            items.append(.failed(session: s.id, title: s.title, at: s.updatedAt))
        }
        self.items = items
        let today = calendar.startOfDay(for: now)
        let week = sessions.filter { now.timeIntervalSince($0.createdAt) < 7 * 86_400 }
        weekSessions = week.count
        weekCost = week.filter { !onPlan($0) }.reduce(0) { $0 + ($1.usage.costUsd ?? 0) }
        perDay = (0..<7).map { i in
            week.count {
                calendar.dateComponents([.day], from: calendar.startOfDay(for: $0.createdAt), to: today).day == 6 - i
            }
        }
        repos = (facts?.repos ?? []).map { repo in
            guard repo.fetchState == .ok else { return RepoLine(repo: repo.repo, text: "Can't fetch", ok: false) }
            let commits = repo.commitsThisMonth == 1 ? "1 commit" : "\(repo.commitsThisMonth) commits"
            let open = repo.openPullRequests.count
            let prs =
                open == 0 ? "no open pull requests" : open == 1 ? "1 open pull request" : "\(open) open pull requests"
            return RepoLine(repo: repo.repo, text: "\(commits) this month · \(prs)", ok: true)
        }
    }

    /// Nothing wants a look and no AI Session ran this week: Pulse says "Nothing is waiting on you." and draws no bars.
    var calm: Bool { items.isEmpty && weekSessions == 0 }

    /// "3 things want a look", or "All calm".
    var headline: String {
        switch items.count {
        case 0: "All calm"
        case 1: "1 thing wants a look"
        default: "\(items.count) things want a look"
        }
    }
}

/// The timeline's columns (Ahmed, 2026-12-12, the mockup's `timeIsl`): each day's events, oldest first, two to a column;
/// the island shows only the whole columns that fit, newest on the right, and pages back and forth by a screenful.
struct TimelineColumn: Equatable, Identifiable {
    var id: String { "\(day.timeIntervalSince1970)-\(index)" }
    let day: Date
    /// Its place in the day, from 0: the first column carries the day's name.
    let index: Int
    let events: [TimelineEvent]

    static let perColumn = 2

    static func columns(_ events: [TimelineEvent], calendar: Calendar = .current) -> [TimelineColumn] {
        var out: [TimelineColumn] = []
        var day: Date?
        var bucket: [TimelineEvent] = []
        func flush() {
            guard let day else { return }
            for (i, start) in stride(from: 0, to: bucket.count, by: perColumn).enumerated() {
                out.append(
                    .init(day: day, index: i, events: Array(bucket[start..<min(start + perColumn, bucket.count)])))
            }
        }
        for event in events.sorted(by: { $0.at < $1.at }) {
            let start = calendar.startOfDay(for: event.at)
            if start != day {
                flush()
                day = start
                bucket = []
            }
            bucket.append(event)
        }
        flush()
        return out
    }

    /// The columns on screen: `fit` of them, `offset` columns back from the newest.
    static func window(count: Int, fit: Int, offset: Int) -> Range<Int> {
        let fit = max(fit, 1)
        let end = max(count - max(offset, 0), min(fit, count))
        return max(0, end - fit)..<end
    }

    /// "Today", "Yesterday", "Thursday 10 Dec".
    static func dayName(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case 0: return "Today"
        case 1: return "Yesterday"
        default: return day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
        }
    }
}

extension TimelineEvent {
    /// The kind in words, with its pull request: "Opened #88", "Asked you a question".
    var words: String {
        switch kind {
        case .started: "Started"
        case .working: "Working"
        case .asked: "Asked you a question"
        case .answered: "Answered"
        case .ready: "Ready to review"
        case .prOpened: number.map { "Opened #\($0)" } ?? "Opened a pull request"
        case .prMerged: number.map { "Merged #\($0)" } ?? "Merged a pull request"
        case .done: "Done"
        case .failed: "Stopped with an error"
        }
    }

    var symbol: String {
        switch kind {
        case .started: Route.sessions.symbol
        case .working: "hammer"
        case .asked: "questionmark.bubble"
        case .answered: "text.bubble"
        case .ready: "checkmark"
        case .prOpened: "arrow.triangle.pull"
        case .prMerged: "arrow.triangle.merge"
        case .done: "checkmark.square"
        case .failed: "exclamationmark.triangle"
        }
    }

    var tone: Tone {
        switch kind {
        case .asked: .caution
        case .failed: .critical
        case .working, .prMerged: .positive
        default: .neutral
        }
    }
}
