import AinkradKit
import Foundation

/// The list as the sidebar shows it, worked out from the stores: what needs you first, then each project with its
/// sessions under Today, This week and Earlier. A plain value with no UI, so the grouping is tested on its own.
struct SessionList: Equatable {
    /// One heading and what it holds.
    struct Group: Identifiable, Equatable {
        enum Kind: Equatable { case needsYou, project }

        let id: String
        let kind: Kind
        let title: String
        /// How many of its sessions are working right now.
        let working: Int
        let buckets: [Bucket]

        var count: Int { buckets.reduce(0) { $0 + $1.sessions.count } }
    }

    /// Sessions last changed in one stretch of time.
    struct Bucket: Identifiable, Equatable {
        enum Age: String, CaseIterable {
            case today = "Today"
            case week = "This week"
            case earlier = "Earlier"
        }

        let age: Age
        let sessions: [Session]
        var id: Age { age }
    }

    let groups: [Group]

    /// Nothing at all matched: the filter or the search left the list empty.
    var isEmpty: Bool { groups.isEmpty }

    /// The sessions in the order the list shows them, for ↑ ↓.
    var order: [Session] { groups.flatMap { $0.buckets.flatMap(\.sessions) } }

    /// - Parameters:
    ///   - sessions: every session, newest change first (the store's order).
    ///   - projects: every project, in the order their groups show.
    ///   - query: words to find in a session's title or its project's name; blank finds all.
    ///   - project: only this project's sessions, or every project's when nil.
    ///   - needing: sessions that need a look though they ask nothing (`SessionGuard`); they join "Needs you".
    init(
        sessions: [Session], projects: [Project], query: String = "", project: String? = nil,
        needing: Set<String> = [], now: Date = .now, calendar: Calendar = .current
    ) {
        let names = Dictionary(projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let words = query.split(whereSeparator: \.isWhitespace)
        let shown = sessions.filter { session in
            guard project == nil || session.projectId == project else { return false }
            let text = session.title + " " + (names[session.projectId] ?? "")
            return words.allSatisfy { text.localizedStandardContains($0) }
        }

        let needsYou = { (session: Session) in session.needsYou || needing.contains(session.id) }
        let waiting = shown.filter(needsYou)
        var groups: [Group] = []
        if !waiting.isEmpty {
            groups.append(
                Group(
                    id: "needs-you", kind: .needsYou, title: "Needs you", working: 0,
                    buckets: [Bucket(age: .today, sessions: waiting)]))
        }
        let rest = Dictionary(grouping: shown.filter { !needsYou($0) }, by: \.projectId)
        // Known projects in their order, then sessions whose project this Mac hasn't loaded (or that was deleted).
        let ids = projects.map(\.id).filter { rest[$0] != nil } + rest.keys.filter { names[$0] == nil }.sorted()
        for id in ids {
            let mine = rest[id] ?? []
            groups.append(
                Group(
                    id: id, kind: .project, title: names[id] ?? "Other project",
                    working: mine.count { $0.state.isRunning },
                    buckets: Self.buckets(mine, now: now, calendar: calendar)))
        }
        self.groups = groups
    }

    /// Splits sessions by when they last changed, keeping their order inside each stretch.
    private static func buckets(_ sessions: [Session], now: Date, calendar: Calendar) -> [Bucket] {
        let byAge = Dictionary(grouping: sessions) { session -> Bucket.Age in
            if calendar.isDate(session.updatedAt, inSameDayAs: now) { return .today }
            let weekAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)) ?? now
            return session.updatedAt >= weekAgo ? .week : .earlier
        }
        return Bucket.Age.allCases.compactMap { age in byAge[age].map { Bucket(age: age, sessions: $0) } }
    }
}
