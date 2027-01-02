import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// Projects: the gallery's search, what a card's live lines and strip say, and New Project's draft.
struct ProjectGalleryTests {
    private let now = Date(timeIntervalSince1970: 1_797_087_600)

    @Test func searchMatchesTheNameOrARepoWithEveryWord() {
        let ledger = project(
            "p1", "Ledger", repos: ["https://github.com/orbit/ledger-api.git", "https://github.com/orbit/ledger-web"])
        let quill = project("p2", "Quill", repos: ["https://github.com/kestrel/quill"])
        #expect(ledger.matches("ledger"))
        #expect(ledger.matches("orbit WEB"))
        #expect(!ledger.matches("quill"))
        #expect(quill.matches("kestrel"))
        #expect(!quill.matches("kestrel api"))
        #expect([ledger, quill].filter { $0.matches("") }.count == 2)
    }

    @Test func liveLinesPutWhatNeedsYouFirstThenTheNewest() {
        let pulse = ProjectPulse(
            sessions: [
                session("a", .working, minutesAgo: 1), session("b", .ended, minutesAgo: 2),
                session("c", .asking, minutesAgo: 30),
            ], now: now)
        #expect(pulse.lines.map(\.sessionID) == ["c", "a"])
        #expect(pulse.lines.map(\.kind) == [.asks, .working])
        #expect(pulse.quiet == nil)
    }

    @Test func theStripNeverRepeatsALiveLine() {
        let pulse = ProjectPulse(
            sessions: [
                session("a", .asking, minutesAgo: 1), session("b", .working, minutesAgo: 2),
                session("c", .working, minutesAgo: 3), session("d", .failed, minutesAgo: 4),
                session("e", .ended, minutesAgo: 60),
            ], now: now)
        // What asks and what failed both need you: they are the picture, and the strip counts only b, c and e.
        #expect(pulse.lines.map(\.sessionID) == ["a", "d"])
        #expect(pulse.lines.map(\.kind.label) == ["Needs you", "Failed"])
        #expect(pulse.parts == [.working(2, more: false), .doneThisWeek(1)])
        #expect(pulse.parts.map(\.text) == ["2 working", "1 done this week"])
        #expect(!pulse.parts.contains { if case .needsYou = $0 { true } else { false } })
    }

    @Test func aQuietProjectSaysWhenItLastWorkedAndANewOneInvitesTheFirst() {
        let quiet = ProjectPulse(
            sessions: [session("a", .ended, minutesAgo: 60 * 24 * 6, title: "Add a word count")], now: now)
        #expect(quiet.quiet == .lastWork(now.addingTimeInterval(-6 * 24 * 3600), "Add a word count"))
        #expect(quiet.lines.isEmpty && quiet.parts.isEmpty)
        #expect(ProjectPulse(sessions: [], now: now).quiet == .new)
        // A session waiting on you is never "quiet", however old.
        #expect(ProjectPulse(sessions: [session("b", .asking, minutesAgo: 60 * 24 * 6)], now: now).quiet == nil)
    }

    @Test func archivedSessionsAreLeftOut() {
        var archived = session("a", .asking, minutesAgo: 1)
        archived.archived = true
        #expect(ProjectPulse(sessions: [archived], now: now).quiet == .new)
    }

    @Test func factsBlendAcrossReposAndNameTheOnesThatCantBeFetched() {
        let facts = Components.Schemas.ProjectFacts(
            repos: [
                repoFacts("api", languages: [("Go", 1)], weekly: [1, 2, 3], month: 5, prs: 2),
                repoFacts("web", languages: [("TypeScript", 0.5), ("Go", 0.5)], weekly: [4, 5], month: 7, prs: 1),
                .init(
                    repo: "docs", fetchState: .cantFetch, reason: "No access", languages: [], commitsThisMonth: 0,
                    weeklyCommits: [], pending: false, lastCommit: nil, openPullRequests: [], branches: []),
            ], fetchedAt: now)
        let summary = FactsSummary(facts)
        #expect(summary.languages.map(\.name) == ["Go", "TypeScript"])
        #expect(summary.languages.first?.share == 0.75)
        #expect(summary.weekly == [1, 6, 8])
        #expect(summary.commitsThisMonth == 12)
        #expect(summary.openPullRequests == 3)
        #expect(summary.cantFetch == ["docs"])
        let pulse = ProjectPulse(sessions: [], facts: summary, now: now)
        #expect(pulse.parts.map(\.text) == ["3 open pull requests", "docs can't fetch"])
    }

    @MainActor @Test func artSlotsFollowCreationSoRenamesAndNewProjectsRepaintNothing() {
        var a = project("p-a", "Zebra", repos: [])
        var b = project("p-b", "Apple", repos: [])
        a.createdAt = now
        b.createdAt = now.addingTimeInterval(60)
        #expect(ProjectsModel.slot(of: "p-a", in: [b, a]) == 0)
        #expect(ProjectsModel.slot(of: "p-b", in: [b, a]) == 1)
        a.name = "Aardvark"
        var c = project("p-c", "Middle", repos: [])
        c.createdAt = now.addingTimeInterval(120)
        // A new project takes the next slot: the count before it, which New Project's preview uses.
        #expect(ProjectsModel.slot(of: "p-c", in: [a, b, c]) == 2)
        #expect(ProjectsModel.slot(of: "p-b", in: [c, a, b]) == 1)
    }

    @Test func aCardReadsItsStatusToVoiceOver() {
        let pulse = ProjectPulse(
            sessions: [session("a", .working, minutesAgo: 1, title: "Speed up search")], now: now)
        #expect(pulse.spoken == "Working: Speed up search")
        #expect(ProjectPulse(sessions: [], now: now).spoken == "No AI Sessions yet")
    }

    // MARK: Fixtures

    private func session(
        _ id: String, _ state: Components.Schemas.SessionState, minutesAgo: Double, title: String = "Task"
    ) -> Session {
        let at = now.addingTimeInterval(-minutesAgo * 60)
        return Session(
            id: id, projectId: "p1", runnerId: "r", agent: "claude", title: title, state: state, branch: nil,
            branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil,
            archived: false, createdAt: at, updatedAt: at)
    }

    private func repoFacts(
        _ repo: String, languages: [(String, Double)], weekly: [Int], month: Int, prs: Int
    ) -> Components.Schemas.RepoFacts {
        .init(
            repo: repo, fetchState: .ok, reason: nil, languages: languages.map { .init(name: $0.0, share: $0.1) },
            commitsThisMonth: month, weeklyCommits: weekly, pending: false, lastCommit: nil,
            openPullRequests: (0..<prs).map {
                .init(
                    number: $0, title: "PR", url: "https://github.com/o/r/pull/\($0)", branch: "b", author: nil,
                    createdAt: now, draft: false)
            }, branches: [])
    }
}

private func project(_ id: String, _ name: String, repos: [String]) -> Project {
    let at = Date(timeIntervalSince1970: 0)
    return Project(
        id: id, name: name, repoUrl: repos.first, defaultBranch: nil, createdAt: at, updatedAt: at,
        repos: repos.enumerated().map {
            .init(
                id: "r\($0.offset)", name: Project.shortName($0.element), repoUrl: $0.element, defaultBranch: "main",
                position: $0.offset)
        })
}

/// New Project: the name from the repos, picking and the tray, reading a pasted link, and the request it sends.
struct NewProjectDraftTests {
    @Test func theNameIsTheReposSharedPrefixElseTheFirstRepo() {
        #expect(NewProjectDraft.name(from: ["orbit/ledger-api", "orbit/ledger-web"]) == "Ledger")
        #expect(NewProjectDraft.name(from: ["orbit/ledger-api"]) == "Ledger Api")
        #expect(NewProjectDraft.name(from: ["a/quill", "b/harbor-crm"]) == "Quill")
        // A shared prefix of two letters is no name: the first repo's.
        #expect(NewProjectDraft.name(from: ["a/abx", "a/aby"]) == "Abx")
        #expect(NewProjectDraft.name(from: ["a/tide_pool.app", "a/tide_pool.web"]) == "Tide Pool")
        #expect(NewProjectDraft.name(from: []) == "")
    }

    @Test func pickingAddsToTheTrayAndPickingAgainTakesItOut() {
        var draft = NewProjectDraft()
        draft.toggle(repo("orbit/ledger-api"))
        draft.toggle(repo("orbit/ledger-web", branch: "development"))
        #expect(draft.picks.map(\.fullName) == ["orbit/ledger-api", "orbit/ledger-web"])
        #expect(draft.picks.map(\.branch) == ["main", "development"])
        #expect(draft.name == "Ledger")
        #expect(draft.canContinue)
        draft.toggle(repo("orbit/ledger-api"))
        #expect(draft.picks.map(\.fullName) == ["orbit/ledger-web"])
        #expect(draft.name == "Ledger Web")
        draft.toggle(draft.picks[0])
        #expect(draft.picks.isEmpty && !draft.canContinue && draft.name.isEmpty)
    }

    @Test func aPickedLinkClearsTheFieldAndSearchFiltersByEveryWord() {
        var draft = NewProjectDraft()
        draft.query = "https://github.com/kestrel/fernweh"
        guard case .link(let full) = draft.reading else {
            Issue.record("not read as a link")
            return
        }
        draft.pickLink(full)
        #expect(draft.query.isEmpty)
        #expect(draft.picks.first?.url == "https://github.com/kestrel/fernweh" && draft.picks.first?.branch == "")
        draft.query = "ledger WEB"
        #expect(
            draft.matches([repo("orbit/ledger-api"), repo("orbit/ledger-web")]).map(\.fullName) == ["orbit/ledger-web"])
    }

    @Test func theFieldReadsSearchesLinksAndBadLinks() {
        #expect(NewProjectDraft.read("ledger") == .search("ledger"))
        #expect(NewProjectDraft.read(" https://github.com/orbit/ledger-api.git ") == .link("orbit/ledger-api"))
        #expect(NewProjectDraft.read("github.com/orbit/ledger-api/") == .link("orbit/ledger-api"))
        #expect(NewProjectDraft.read("www.github.com/orbit/ledger") == .link("orbit/ledger"))
        #expect(
            NewProjectDraft.read("https://gitlab.com/orbit/ledger")
                == .bad("Only GitHub links work for now. Paste a link like github.com/owner/repo."))
        #expect(
            NewProjectDraft.read("https://github.com/orbit")
                == .bad("That link has no repo name. Paste a link like github.com/owner/repo."))
    }

    @Test func theRequestCarriesTheNameAndEachReposBranchButNoMachine() throws {
        var draft = NewProjectDraft()
        draft.toggle(repo("orbit/ledger-api"))
        draft.pickLink("orbit/ledger-docs")
        draft.setBranch("  release ", of: "orbit/ledger-api")
        draft.name = "  Ledger  "
        let request = draft.request
        #expect(request.name == "Ledger")
        #expect(
            request.repos?.map(\.url) == [
                "https://github.com/orbit/ledger-api.git", "https://github.com/orbit/ledger-docs",
            ])
        // An empty branch is left for Core to take from GitHub.
        // A branch other than GitHub's default is the repo's own base.
        #expect(request.repos?.map(\.defaultBranch) == [nil, nil])
        #expect(request.repos?.map(\.baseBranch) == ["release", nil])
        #expect(request.repoUrl == nil)
        let json = try #require(String(data: try JSONEncoder().encode(request), encoding: .utf8))
        // A project has no machine: Core picks one for each session.
        #expect(!json.contains("runner_id") && json.contains(#""base_branch":"release""#))
        draft.name = " "
        #expect(!draft.canCreate)
    }

    @Test func loadedBranchesPickTheDefaultOnlyWhereNoneIsChosenAndTheRequestSendsIt() {
        var draft = NewProjectDraft()
        draft.toggle(repo("orbit/ledger-api", branch: "development"))
        draft.pickLink("orbit/ledger-docs")
        #expect(draft.branchesToLoad == ["orbit/ledger-api", "orbit/ledger-docs"])
        draft.keep(.loading, of: "orbit/ledger-docs")
        #expect(draft.picks.map(\.branch) == ["development", ""])
        draft.keep(.loaded(default: "trunk", names: ["trunk", "alpha"]), of: "orbit/ledger-docs")
        draft.keep(.loaded(default: "development", names: ["development", "release"]), of: "orbit/ledger-api")
        #expect(draft.picks.map(\.branch) == ["development", "trunk"])
        #expect(draft.branchesToLoad.isEmpty)
        draft.setBranch("release", of: "orbit/ledger-api")
        // Loading again never overrides a branch already picked; a failed load keeps it too.
        draft.keep(.failed("Can't find that repo."), of: "orbit/ledger-api")
        #expect(draft.request.repos?.map(\.defaultBranch) == [nil, "trunk"])
        #expect(draft.request.repos?.map(\.baseBranch) == ["release", nil])
    }

    @Test func sshLinksReadAsGitHubLinks() {
        #expect(NewProjectDraft.read("git@github.com:orbit/ledger-api.git") == .link("orbit/ledger-api"))
        #expect(NewProjectDraft.read("git@github.com:orbit/ledger") == .link("orbit/ledger"))
        #expect(NewProjectDraft.read("ssh://git@github.com/orbit/ledger-api.git") == .link("orbit/ledger-api"))
        #expect(NewProjectDraft.read("ssh://git@github.com/orbit/ledger") == .link("orbit/ledger"))
    }

    @Test func theEleventhPickIsRefusedAndSaysSo() {
        var draft = NewProjectDraft()
        for i in 0..<10 { draft.toggle(repo("o/r\(i)")) }
        #expect(draft.picks.count == 10 && !draft.full)
        draft.toggle(repo("o/r10"))
        #expect(draft.picks.count == 10 && draft.full)
        draft.toggle(repo("o/r0"))
        #expect(draft.picks.count == 9 && !draft.full)
    }

    @Test func addRepoSkipsTheProjectsOwnReposAndCountsThemInTheCap() {
        var draft = NewProjectDraft()
        draft.addingTo = "p1"
        draft.taken = Set((0..<8).map { "o/r\($0)" })
        draft.used = ["o/x"]
        draft.toggle(repo("O/R1"))
        #expect(draft.picks.isEmpty && draft.isTaken("o/R1"))
        draft.toggle(repo("o/a"))
        draft.toggle(repo("o/b"))
        draft.toggle(repo("o/c"))
        #expect(draft.picks.map(\.fullName) == ["o/a", "o/b"] && draft.full)
        // "Already in a project" is New Project's note only.
        #expect(!draft.isUsed("o/x"))
        draft.addingTo = nil
        #expect(draft.isUsed("O/X"))
    }

    @Test func searchMergesGitHubsHitsAfterTheListedOnesOnce() {
        let merged = NewProjectDraft.merge([repo("o/a"), repo("o/b")], [repo("O/B"), repo("o/c")])
        #expect(merged.map(\.fullName) == ["o/a", "o/b", "o/c"])
    }

    @Test func aPartlyFailedAddDropsWhatWentInAndSaysWhichFailed() {
        var draft = NewProjectDraft()
        draft.toggle(repo("o/a"))
        draft.toggle(repo("o/b"))
        draft.toggle(repo("o/c"))
        draft.drop(["o/a", "o/b"])
        #expect(draft.picks.map(\.fullName) == ["o/c"])
        #expect(
            NewProjectDraft.partlyAdded(["o/a", "o/b"], failed: "o/c", why: "Can't find it.")
                == "Added o/a and o/b. o/c wasn't added: Can't find it.")
        #expect(NewProjectDraft.partlyAdded([], failed: "o/c", why: "No.") == "o/c wasn't added: No.")
        #expect(NewProjectDraft.list(["a", "b", "c"]) == "a, b and c")
        #expect(NewProjectDraft.list(["a"]) == "a")
    }

    private func repo(_ full: String, branch: String = "main") -> GitHubRepo {
        GitHubRepo(fullName: full, cloneUrl: "https://github.com/\(full).git", defaultBranch: branch, _private: true)
    }
}
