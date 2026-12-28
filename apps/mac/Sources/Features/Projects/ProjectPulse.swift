import AinkradKit
import AinkradUI
import Foundation

/// What one gallery card says about a project's work, from its AI Sessions and its facts (Ahmed, 2026-12-12, the
/// Projects mockup): the live lines are the latest two sessions, those that need you first; a project quiet for two days
/// says when it last worked instead; the strip under the card counts only what the live lines don't already say.
struct ProjectPulse: Equatable {
    /// One session on the card's picture: its state as a word, its title, and when.
    struct Line: Equatable {
        enum Kind: Equatable {
            case needsYou, working, ready, interrupted, stopped, done

            var word: String {
                switch self {
                case .needsYou: "Needs you"
                case .working: "Working"
                case .ready: "Ready"
                case .interrupted: "Interrupted"
                case .stopped: "Stopped"
                case .done: "Done"
                }
            }

            init(_ state: Components.Schemas.SessionState) {
                switch state {
                case .asking: self = .needsYou
                case .starting, .working: self = .working
                case .waiting: self = .ready
                case .interrupted: self = .interrupted
                case .failed: self = .stopped
                case .ended: self = .done
                }
            }
        }

        let kind: Kind
        let sessionID: String
        let title: String
        let at: Date
    }

    /// What the picture says when there is nothing live to show.
    enum Quiet: Equatable {
        /// No AI Session yet.
        case new
        /// The newest work is older than two days: when, and its title.
        case lastWork(Date, String)
    }

    /// One count of the strip under the card. `more` when a session of the same kind is already a live line.
    enum Part: Equatable {
        case needsYou(Int, more: Bool)
        case working(Int, more: Bool)
        case ready(Int, more: Bool)
        case stopped(Int, more: Bool)
        case doneThisWeek(Int)
        case openPullRequests(Int)
        case cantFetch(repo: String)
    }

    let lines: [Line]
    let quiet: Quiet?
    let parts: [Part]
    /// When it last worked, for the card's corner; nil for a project without sessions.
    let lastActive: Date?

    static let liveLines = 2
    /// Older than this, the card says "Last work …" instead of live lines.
    static let quietAfter: TimeInterval = 2 * 24 * 3600
    static let week: TimeInterval = 7 * 24 * 3600

    init(sessions all: [Session], facts: FactsSummary? = nil, now: Date) {
        let sessions = all.filter { $0.archived != true }.sorted { $0.updatedAt > $1.updatedAt }
        lastActive = sessions.first?.updatedAt
        // Needs you first, then the newest; each session once.
        var picked: [Session] = []
        for session in sessions.filter(\.needsYou) + sessions where picked.count < Self.liveLines {
            if !picked.contains(where: { $0.id == session.id }) { picked.append(session) }
        }
        let newest = picked.first
        if newest == nil {
            quiet = .new
            lines = []
        } else if let newest, !newest.needsYou, !newest.state.isRunning,
            now.timeIntervalSince(newest.updatedAt) > Self.quietAfter
        {
            quiet = .lastWork(newest.updatedAt, newest.title)
            lines = []
            picked = [newest]
        } else {
            quiet = nil
            lines = picked.map { Line(kind: Line.Kind($0.state), sessionID: $0.id, title: $0.title, at: $0.updatedAt) }
        }
        let shown = Set(picked.map(\.id))
        let rest = sessions.filter { !shown.contains($0.id) }
        func count(_ kinds: [Line.Kind]) -> (Int, Bool) {
            let n = rest.count { kinds.contains(Line.Kind($0.state)) }
            let more = picked.contains { kinds.contains(Line.Kind($0.state)) }
            return (n, more)
        }
        var parts: [Part] = []
        let need = count([.needsYou])
        if need.0 > 0 { parts.append(.needsYou(need.0, more: need.1)) }
        let working = count([.working])
        if working.0 > 0 { parts.append(.working(working.0, more: working.1)) }
        let stopped = count([.stopped, .interrupted])
        if stopped.0 > 0 { parts.append(.stopped(stopped.0, more: stopped.1)) }
        let ready = count([.ready])
        if ready.0 > 0 { parts.append(.ready(ready.0, more: ready.1)) }
        let done = rest.count { $0.state == .ended && now.timeIntervalSince($0.updatedAt) < Self.week }
        if done > 0 { parts.append(.doneThisWeek(done)) }
        if let facts {
            if facts.openPullRequests > 0 { parts.append(.openPullRequests(facts.openPullRequests)) }
            parts += facts.cantFetch.map { .cantFetch(repo: $0) }
        }
        self.parts = parts
    }
}

extension ProjectPulse {
    /// What the card's picture says, for VoiceOver: "Needs you: Fix login, Working: Speed up search".
    var spoken: String {
        switch quiet {
        case .new: "No AI Sessions yet"
        case .lastWork(_, let title): "Last work: \(title)"
        case nil: lines.map { "\($0.kind.word): \($0.title)" }.joined(separator: ", ")
        }
    }
}

extension ProjectPulse.Part {
    /// The words of the strip: "1 more working", "3 open pull requests", "admin can't fetch".
    var text: String {
        func n(_ count: Int, _ more: Bool) -> String { more ? "\(count) more" : "\(count)" }
        switch self {
        case .needsYou(let c, let more): return "\(n(c, more)) need\(c == 1 ? "s" : "") you"
        case .working(let c, let more): return "\(n(c, more)) working"
        case .ready(let c, let more): return "\(n(c, more)) ready"
        case .stopped(let c, let more): return "\(n(c, more)) stopped"
        case .doneThisWeek(let c): return "\(c) done this week"
        case .openPullRequests(let c): return c == 1 ? "1 open pull request" : "\(c) open pull requests"
        case .cantFetch(let repo): return "\(repo) can't fetch"
        }
    }
}

/// A project's facts from GitHub, blended across its repos the way the card shows them: language shares averaged over
/// the repos that answered, commits summed week by week, open pull requests counted, and the repos that couldn't be
/// fetched named.
struct FactsSummary: Equatable {
    let languages: [LanguageShare]
    let weekly: [Int]
    let commitsThisMonth: Int
    let openPullRequests: Int
    let cantFetch: [String]

    init(_ facts: Components.Schemas.ProjectFacts) {
        let ok = facts.repos.filter { $0.fetchState == .ok }
        var shares: [String: Double] = [:]
        for repo in ok {
            for lang in repo.languages { shares[lang.name, default: 0] += lang.share / Double(ok.count) }
        }
        languages = shares.sorted { $0.value > $1.value }.map { LanguageShare($0.key, $0.value) }
        let weeks = ok.map(\.weeklyCommits.count).max() ?? 0
        // Each repo's weeks end this week: align them on the right before summing.
        weekly = (0..<weeks).map { i in
            ok.reduce(0) { sum, repo in
                let at = repo.weeklyCommits.count - weeks + i
                return sum + (at >= 0 ? repo.weeklyCommits[at] : 0)
            }
        }
        commitsThisMonth = ok.reduce(0) { $0 + $1.commitsThisMonth }
        openPullRequests = ok.reduce(0) { $0 + $1.openPullRequests.count }
        cantFetch = facts.repos.filter { $0.fetchState == .cantFetch }.map(\.repo)
    }
}

extension Project {
    /// Its repos, first to last; a project stored before projects held several shows its one repo URL.
    var repoList: [Components.Schemas.ProjectRepo] {
        if let repos, !repos.isEmpty { return repos.sorted { $0.position < $1.position } }
        guard let url = repoUrl else { return [] }
        return [.init(id: id, name: Self.shortName(url), repoUrl: url, defaultBranch: defaultBranch, position: 0)]
    }

    /// "owner/name" from a GitHub URL, or the URL's last part.
    static func fullName(_ url: String) -> String {
        let parts = (url.hasSuffix(".git") ? String(url.dropLast(4)) : url).split(separator: "/")
        return parts.suffix(2).joined(separator: "/")
    }

    static func shortName(_ url: String) -> String { String(fullName(url).split(separator: "/").last ?? "") }

    /// Search: every word in its name or one of its repos.
    func matches(_ query: String) -> Bool {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        let text = ([name] + repoList.flatMap { [$0.name, Self.fullName($0.repoUrl)] }).joined(separator: " ")
            .lowercased()
        return words.allSatisfy { text.contains($0) }
    }
}
