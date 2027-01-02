import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// The project page: Pulse's rules, the timeline's columns and paging, which branches may be deleted, the body that
/// starts an AI Session from here, and the rail's counts.
struct ProjectPageTests {
    private let now = Date(timeIntervalSince1970: 1_797_087_600)
    private let day: TimeInterval = 86_400
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    // MARK: Stale branches

    @Test func staleBranchesNeverIncludeOnesInASessionTheDefaultOrOneWithAnOpenPullRequest() {
        let facts = ProjectFacts(
            repos: [
                repo(
                    "api",
                    branches: [
                        ("main", 90, false), ("old/idea", 45, false), ("busy/one", 60, true), ("fresh", 3, false),
                        ("reviewed", 50, false),
                    ], prBranches: ["reviewed"]),
                repo("web", branches: [("try/webgl", 41, false), ("develop", 70, false)], defaultBranch: "develop"),
            ], fetchedAt: now)
        let stale = StaleBranch.all(facts, project: atlas(webDefault: "develop"), now: now, after: 30)
        #expect(stale.map(\.id) == ["api/old/idea", "web/try/webgl"])
        #expect(stale.map(\.days) == [45, 41])
        #expect(StaleBranch.all(nil, project: atlas(), now: now).isEmpty)
    }

    @Test func aRepoThatCantBeFetchedOffersNoBranches() {
        var web = repo("web", branches: [("old", 99, false)])
        web.fetchState = .cantFetch
        #expect(StaleBranch.all(ProjectFacts(repos: [web], fetchedAt: now), project: atlas(), now: now).isEmpty)
    }

    @MainActor @Test func aBranchUsedAgainAfterItsMergeIsNotSaidToBeSafe() throws {
        var api = repo("api", branches: [("main", 1, false), ("fix/a", 3, false)])
        api.mergedPullRequests = [
            .init(
                number: 36, url: "https://github.com/o/api/pull/36", branch: "fix/a",
                mergedAt: now.addingTimeInterval(-5 * 86_400))
        ]
        let facts = ProjectFacts(repos: [api], fetchedAt: now)
        let item = try #require(BranchItem.all(facts, project: atlas(), stale: []).first)
        #expect(item.merged == nil && !item.safe && !item.deletable)
        #expect(BranchItem.loss([item]) == "1 is not merged: its commits may exist only there.")
    }

    @MainActor @Test func aBranchMayGoWhenItsWorkIsSafeOrItWentStaleAndTheWordsSayWhatIsLost() throws {
        var api = repo(
            "api",
            branches: [
                ("main", 1, false), ("fix/a", 3, false), ("empty", 4, false), ("wip", 5, false), ("spike", 63, false),
                ("old", 70, false), ("busy", 80, true),
            ])
        api.mergedPullRequests = [
            .init(number: 36, url: "https://github.com/o/api/pull/36", branch: "fix/a", mergedAt: now)
        ]
        for (name, ahead) in [("empty", 0), ("wip", 2), ("spike", 3)] {
            api.branches[try #require(api.branches.firstIndex { $0.name == name })].ahead = ahead
        }
        let facts = ProjectFacts(repos: [api], fetchedAt: now)
        let stale = StaleBranch.all(facts, project: atlas(), now: now, after: 30)
        let items = BranchItem.all(facts, project: atlas(), stale: stale)
        let item = { (name: String) in try #require(items.first { $0.name == name }) }
        // Newest commit first, without the default branch.
        #expect(items.map(\.name) == ["fix/a", "empty", "wip", "spike", "old", "busy"])
        // Merged, or nothing of its own: safe. Stale: may go, but its commits are named. In use or in work: stays.
        #expect(try item("fix/a").safe && item("fix/a").deletable && item("fix/a").merged == 36)
        #expect(try item("empty").safe && item("empty").deletable)
        #expect(try !item("wip").safe && !item("wip").deletable)
        #expect(try !item("spike").safe && item("spike").deletable)
        #expect(try !item("busy").deletable)
        #expect(BranchItem.all(facts, project: atlas(), stale: stale, gone: ["api/spike"]).count == 5)

        #expect(BranchItem.loss([try item("fix/a")]) == "It is merged. Nothing is lost.")
        #expect(BranchItem.loss([try item("fix/a"), try item("empty")]) == "All 2 are merged. Nothing is lost.")
        #expect(
            BranchItem.loss([try item("fix/a"), try item("spike")], numbered: true)
                == "1 is merged (#36): nothing is lost there. 1 is not merged: its commits exist only there.")
        // GitHub didn't say how many commits only "old" has: nobody knows they are lost.
        #expect(
            BranchItem.loss([try item("spike"), try item("old")])
                == "2 are not merged: their commits may exist only there.")
        #expect(
            BranchItem.names([try item("fix/a"), try item("spike"), try item("old")])
                == "api: fix/a, spike (not merged, 3 commits), old (not merged)")
        #expect(ProjectBranchesPage.deleteTitle(1) == "Delete 1 Branch…")
        #expect(ProjectBranchesPage.deleteTitle(4) == "Delete 4 Branches…")
    }

    // MARK: Pulse

    @Test func pulseListsWhatWantsALookEachOnce() {
        var cant = repo("web", branches: [])
        cant.fetchState = .cantFetch
        cant.reason = "GitHub needs you to sign in again."
        let facts = ProjectFacts(
            repos: [
                repo("api", branches: [("old/idea", 45, false)], prs: [(7, 3), (8, 1)]), cant,
            ], fetchedAt: now)
        let sessions = [
            session("a", .asking, hoursAgo: 1), session("b", .failed, hoursAgo: 20),
            session("c", .failed, hoursAgo: 24 * 9),
            session("d", .working, hoursAgo: 2),
        ]
        let health = ProjectHealth(
            project: atlas(), sessions: sessions, facts: facts, now: now, calendar: utc, staleAfter: 30,
            offerCleanup: true)
        #expect(health.items.map(\.id) == ["fetch:web", "ask:a", "pr:api#7", "stale", "failed:b"])
        #expect(health.headline == "5 things want a look")
        #expect(health.repos.map(\.text) == ["2 open pull requests", "Can't fetch"])
    }

    /// GitHub counts a month's commits on the default branch only: work still on its branches is said as that, and a
    /// repo where nothing happened has no line.
    @Test func aRepoLineSaysWhereTheMonthsWorkIs() {
        var merged = repo("api", branches: [("main", 0, false), ("feat/a", 1, false), ("old", 80, false)])
        merged.commitsThisMonth = 12
        let facts = ProjectFacts(
            repos: [
                merged, repo("import", branches: [("main", 80, false), ("chore/import", 0, false)], prs: [(1, 0)]),
                repo("quiet", branches: [("main", 80, false)]),
            ], fetchedAt: now)
        let health = ProjectHealth(project: atlas(), sessions: [], facts: facts, now: now, calendar: utc)
        #expect(
            health.repos.map(\.text) == [
                "12 commits this month · work on 1 branch", "Work on 1 branch this month · 1 open pull request",
            ])
        #expect(health.repos.map(\.repo) == ["api", "import"])
        #expect(FactsSummary(facts, now: now).month == "12 commits this month · work on 2 branches")
        #expect(FactsSummary(ProjectFacts(repos: [], fetchedAt: now), now: now).month == "0 commits this month")
    }

    /// Checks that failed, or still run after 45 minutes, on a pull request an AI Session opened want a look; ones that
    /// pass, run, or never started are only said on the row.
    @Test func checksThatFailedOrHangWantALook() {
        func opened(_ id: String, _ state: Checks.StatePayload, minutesAgo: Double) -> Session {
            var s = session(id, .waiting, hoursAgo: 1)
            s.branches = [
                .init(
                    name: "fix/\(id)", prUrl: "https://github.com/example/api/pull/\(id.count)",
                    checks: Checks(state: state, since: now.addingTimeInterval(-minutesAgo * 60)))
            ]
            return s
        }
        let sessions = [
            opened("a", .failed, minutesAgo: 5), opened("bb", .running, minutesAgo: 90),
            opened("ccc", .running, minutesAgo: 10), opened("dddd", .passed, minutesAgo: 5),
            opened("eeeee", .none, minutesAgo: 5),
        ]
        let health = ProjectHealth(project: atlas(), sessions: sessions, facts: nil, now: now, calendar: utc)
        #expect(health.items.map(\.id) == ["checks:a#1", "checks:bb#2"])
        let words = sessions.compactMap { $0.checksLabel(now: now) }
        #expect(
            words == [
                "Checks failed", "Checks have run for 1 h", "Checks are running", "Checks passed", "No checks ran",
            ])
        // Several pull requests: the one that wants a look is the one named.
        var both = sessions[3]
        both.branches = (sessions[3].branches ?? []) + (sessions[0].branches ?? [])
        #expect(both.checksLabel(now: now) == "Checks failed on #1")
        #expect(session("f", .waiting, hoursAgo: 1).checksLabel(now: now) == nil)
    }

    /// New AI Session's "starting from" picker: each repo's open pull requests, then its branches; never the default
    /// branch, never a pull request's branch twice, and one a live AI Session is on can't be picked.
    @MainActor @Test func aNewSessionCanStartOnABranchOrAPullRequest() {
        let facts = ProjectFacts(
            repos: [
                repo(
                    "api", branches: [("main", 0, false), ("feat/a", 1, false), ("busy", 2, true), ("pr/7", 3, false)],
                    prs: [(7, 1)]),
                repo("web", branches: [("main", 0, false), ("fix/b", 1, false)]),
            ], fetchedAt: now)
        let choices = StartChoice.all(facts, project: atlas())
        #expect(choices.map(\.title) == ["#7 PR 7", "feat/a", "busy", "fix/b"])
        #expect(choices.map(\.note) == ["pr/7 · api", "api", "An AI Session is on it", "web"])
        #expect(choices.map(\.enabled) == [true, true, false, true])
        #expect(choices[0].focus == StartFocus(repo: "api", branch: "pr/7", pr: 7))
        #expect(StartChoice.all(nil, project: atlas()).isEmpty)

        // The pick goes out as the session's focus, and only for a project that has that repo.
        var draft = SessionDraft()
        draft.start = choices[3].focus
        #expect(draft.start(in: atlas()) == StartFocus(repo: "web", branch: "fix/b"))
        var other = atlas()
        other.repos = other.repos?.filter { $0.name == "api" }
        #expect(draft.start(in: other) == nil)
        let body = Operations.CreateSession.Input.Body.JsonPayload(projectId: "p1", agent: "claude", prompt: "Go")
        #expect(body.starting(on: draft.start).focus == .init(repo: "web", branch: "fix/b", pr: nil))
        #expect(body.starting(on: nil).focus == nil)
        draft.sent([])
        #expect(draft.start == nil)
    }

    @Test func aQuietProjectIsCalmAndCountsItsWeek() {
        var cheap = session("a", .ended, hoursAgo: 30)
        cheap.usage.costUsd = 0.5
        var old = session("b", .ended, hoursAgo: 24 * 10)
        old.usage.costUsd = 9
        let health = ProjectHealth(
            project: atlas(), sessions: [cheap, old, session("c", .waiting, hoursAgo: 1)], facts: nil, now: now,
            calendar: utc)
        #expect(health.items.isEmpty)
        #expect(health.headline == "All calm")
        #expect(health.weekSessions == 2)
        #expect(health.weekCost == 0.5)
        #expect(health.perDay.count == 7 && health.perDay.reduce(0, +) == 2)
        #expect(health.perDay.last == 1)
    }

    @Test func subscriptionSessionsAddNoCost() {
        var plan = session("a", .ended, hoursAgo: 2)
        plan.usage.costUsd = 1.6
        let health = ProjectHealth(
            project: atlas(), sessions: [plan], facts: nil, now: now, calendar: utc, onPlan: { $0.id == "a" })
        #expect(health.weekSessions == 1)
        #expect(health.weekCost == 0)
    }

    @Test func pulseIsCalmOnlyWithNothingToLookAtAndNoWeek() {
        let empty = ProjectHealth(project: atlas(), sessions: [], facts: nil, now: now)
        #expect(empty.calm)
        let busy = ProjectHealth(project: atlas(), sessions: [session("s", .ended, hoursAgo: 1)], facts: nil, now: now)
        #expect(!busy.calm && busy.weekSessions == 1)
    }

    @Test func archivedSessionsDontAskForALook() {
        var asking = session("a", .asking, hoursAgo: 1)
        asking.archived = true
        #expect(ProjectHealth(project: atlas(), sessions: [asking], facts: nil, now: now).items.isEmpty)
    }

    // MARK: Timeline

    @Test func eventsGroupByDayTwoToAColumnOldestFirst() {
        let events = [3.0, 2.9, 2.8, 1.5, 0.2].map { event(daysAgo: $0) }
        let columns = TimelineColumn.columns(events.reversed(), calendar: utc)
        #expect(columns.map(\.events.count) == [2, 1, 1, 1])
        #expect(columns.map(\.index) == [0, 1, 0, 0])
        #expect(columns.first?.events.first?.at == events[0].at)
    }

    @Test func theWindowShowsTheNewestColumnsThenPagesBack() {
        #expect(TimelineColumn.window(count: 10, fit: 4, offset: 0) == 6..<10)
        #expect(TimelineColumn.window(count: 10, fit: 4, offset: 4) == 2..<6)
        // Past the oldest, the window stays full instead of shrinking.
        #expect(TimelineColumn.window(count: 10, fit: 4, offset: 9) == 0..<4)
        #expect(TimelineColumn.window(count: 2, fit: 4, offset: 0) == 0..<2)
        #expect(TimelineColumn.window(count: 0, fit: 4, offset: 0).isEmpty)
    }

    @Test func dayNamesAreTodayYesterdayThenTheDate() {
        let today = utc.startOfDay(for: now)
        #expect(TimelineColumn.dayName(today, now: now, calendar: utc) == "Today")
        #expect(TimelineColumn.dayName(today - day, now: now, calendar: utc) == "Yesterday")
        #expect(TimelineColumn.dayName(today - 3 * day, now: now, calendar: utc) != "Yesterday")
    }

    // MARK: Starting from here

    @Test func theStartBodyCarriesTheFocusOnlyWhenARepoIsPicked() {
        let pr = StartFocus(repo: "web", branch: "feat/x", pr: 88).body(
            project: "p1", agent: "claude", runner: "r1", prompt: "Fix it")
        #expect(pr.projectId == "p1" && pr.agent == "claude" && pr.runnerId == "r1" && pr.prompt == "Fix it")
        #expect(pr.focus == .init(repo: "web", branch: "feat/x", pr: 88))
        #expect(pr.branch == nil)
        #expect(StartFocus.project.body(project: "p1", agent: "claude", runner: nil, prompt: "x").focus == nil)
    }

    @Test func theFocusSaysWhereItStarts() {
        let p = atlas()
        #expect(StartFocus.project.label(p) == "Atlas · all repos")
        #expect(StartFocus(repo: "web").label(p) == "web · main")
        #expect(StartFocus(repo: "web", branch: "feat/x", pr: 88).label(p) == "PR #88 · web")
        #expect(StartFocus(repo: "api", branch: "feat/x").label(p) == "feat/x · api")
    }

    // MARK: Rail

    @Test func theRailCountsOnlyWhatAsks() {
        let sessions = [session("a", .asking, hoursAgo: 1), session("b", .working, hoursAgo: 1)]
        #expect(ProjectSection.badge(.overview, sessions: sessions, stale: 3) == nil)
        #expect(ProjectSection.badge(.sessions, sessions: sessions, stale: 0) == 1)
        #expect(ProjectSection.badge(.sessions, sessions: [session("b", .working, hoursAgo: 1)], stale: 0) == nil)
        #expect(ProjectSection.badge(.branches, sessions: [], stale: 3) == 3)
        #expect(ProjectSection.badge(.branches, sessions: [], stale: 0) == nil)
    }

    // MARK: Fixtures

    private func atlas(webDefault: String = "main") -> Project {
        let at = Date(timeIntervalSince1970: 0)
        return Project(
            id: "p1", name: "Atlas", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at,
            repos: [
                .init(id: "r0", name: "api", repoUrl: "https://github.com/o/api", defaultBranch: "main", position: 0),
                .init(
                    id: "r1", name: "web", repoUrl: "https://github.com/o/web", defaultBranch: webDefault, position: 1),
            ])
    }

    /// `branches`: name, days since its last commit, whether a live session has it. `prs`: number, days open.
    private func repo(
        _ name: String, branches: [(String, Double, Bool)], prBranches: [String] = [], prs: [(Int, Double)] = [],
        defaultBranch: String = "main"
    ) -> RepoFacts {
        let open =
            prBranches.map { (0, 0.0, $0) } + prs.map { ($0.0, $0.1, "pr/\($0.0)") }
        return RepoFacts(
            repo: name, fetchState: .ok, reason: nil, languages: [], commitsThisMonth: 0, weeklyCommits: [],
            pending: false, lastCommit: nil,
            openPullRequests: open.map {
                .init(
                    number: $0.0, title: "PR \($0.0)", url: "https://github.com/o/\(name)/pull/\($0.0)", branch: $0.2,
                    author: nil, createdAt: now - $0.1 * day, draft: false)
            },
            branches: branches.map { .init(name: $0.0, lastCommitAt: now - $0.1 * day, inSession: $0.2) })
    }

    private func session(_ id: String, _ state: Components.Schemas.SessionState, hoursAgo: Double) -> Session {
        let at = now - hoursAgo * 3600
        return Session(
            id: id, projectId: "p1", runnerId: "r", agent: "claude", title: "Task \(id)", state: state, branch: nil,
            branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil,
            archived: false, createdAt: at, updatedAt: at)
    }

    private func event(daysAgo: Double) -> TimelineEvent {
        TimelineEvent(at: now - daysAgo * day, kind: .started, sessionId: "s", sessionTitle: "T")
    }
}
