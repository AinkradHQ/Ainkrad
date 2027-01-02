import AinkradKit
import Foundation

typealias GitHubRepo = Operations.ListGithubRepos.Output.Ok.Body.JsonPayloadPayload
typealias GitHubBranches = Operations.ListGithubBranches.Output.Ok.Body.JsonPayload

/// New Project while it is being filled in (Ahmed, 2026-12-12, the mockup's two-step sheet): 1) pick one or more repos,
/// by search or by a pasted GitHub link; 2) confirm the name and each repo's base branch.
struct NewProjectDraft: Equatable {
    enum Step: Equatable { case repos, confirm }

    /// A repo in the selection, first picked first.
    struct Pick: Equatable, Identifiable {
        var id: String { fullName }
        /// "owner/name".
        let fullName: String
        let url: String
        let isPrivate: Bool
        /// The branch new AI Sessions start from: GitHub's default, or the one picked; empty lets Core ask GitHub.
        var branch: String
        /// GitHub's default branch, once known.
        var githubDefault = ""

        /// What Core is asked to add. A branch other than GitHub's default is the repo's own base, so the repo's
        /// default stays what GitHub says.
        var request: Components.Schemas.NewProjectRepo {
            let branch = self.branch.trimmingCharacters(in: .whitespaces)
            let own = !branch.isEmpty && branch != githubDefault
            return .init(
                url: url, defaultBranch: own || branch.isEmpty ? nil : branch, baseBranch: own ? branch : nil)
        }
    }

    /// A picked repo's branches, loaded once when the second step opens.
    enum BranchList: Equatable {
        case loading
        /// The default first, then by name (Core sorts them).
        case loaded(default: String, names: [String])
        /// Why they couldn't load; the repo keeps its default branch.
        case failed(String)
    }

    /// What the search field holds.
    enum Query: Equatable {
        case search(String)
        /// A good GitHub link: "owner/name".
        case link(String)
        /// A link that can't work, with the reason and the fix.
        case bad(String)
    }

    var step = Step.repos
    var query = ""
    private(set) var picks: [Pick] = []
    /// Filled from the picks' names; the person can change it on the second step.
    var name = ""
    /// Settings → Projects → Base branch: picked for a repo that has it, in place of GitHub's default.
    var preferredBase: String?
    /// Each picked repo's branches by full name, kept while the sheet is open.
    var branchLists: [String: BranchList] = [:]
    /// Add Repo… on a project's page: the picked repos join this project instead of making a new one.
    var addingTo: String?
    /// Add Repo…: the project's own repos ("owner/name", lowercased), which can't be picked again.
    var taken: Set<String> = []
    /// New Project: repos some project has already ("owner/name", lowercased), noted on their rows.
    var used: Set<String> = []
    /// The last pick was refused: the project would hold more than `mostRepos`.
    private(set) var full = false

    /// The most repos a project holds (contracts: `POST /projects`).
    static let mostRepos = 10

    var reading: Query { Self.read(query) }
    var canContinue: Bool { !picks.isEmpty }
    var canCreate: Bool { !trimmedName.isEmpty && !picks.isEmpty }
    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    func isPicked(_ fullName: String) -> Bool { picks.contains { $0.fullName.lowercased() == fullName.lowercased() } }

    /// Add Repo…: the repo is in the project already.
    func isTaken(_ fullName: String) -> Bool { taken.contains(fullName.lowercased()) }

    /// New Project: another project has the repo (it can still be picked).
    func isUsed(_ fullName: String) -> Bool { addingTo == nil && used.contains(fullName.lowercased()) }

    /// How many more repos can be picked: the project holds at most `mostRepos`, its own included.
    var room: Int { Self.mostRepos - taken.count }

    /// Adds a repo from the list, or takes it out when it is in already. A pasted link that was picked clears the field.
    mutating func toggle(_ repo: GitHubRepo) {
        toggle(
            Pick(
                fullName: repo.fullName, url: repo.cloneUrl, isPrivate: repo._private, branch: repo.defaultBranch,
                githubDefault: repo.defaultBranch))
    }

    /// Adds the repo the pasted link names; its branch is left for Core to fill from GitHub.
    mutating func pickLink(_ fullName: String) {
        toggle(Pick(fullName: fullName, url: "https://github.com/\(fullName)", isPrivate: false, branch: ""))
    }

    mutating func toggle(_ pick: Pick) {
        full = false
        if let at = picks.firstIndex(where: { $0.fullName.lowercased() == pick.fullName.lowercased() }) {
            picks.remove(at: at)
        } else if isTaken(pick.fullName) {
            return
        } else if picks.count < room {
            picks.append(pick)
        } else {
            full = true
        }
        if case .link = reading { query = "" }
        name = Self.name(from: picks.map(\.fullName))
    }

    mutating func setBranch(_ branch: String, of fullName: String) {
        guard let at = picks.firstIndex(where: { $0.fullName == fullName }) else { return }
        picks[at].branch = branch
    }

    /// Keeps a repo's branches and picks its default branch when none is chosen yet (a pasted link's); Settings' base
    /// branch instead, when the repo has it and GitHub's default is still the one chosen.
    mutating func keep(_ list: BranchList, of fullName: String) {
        branchLists[fullName] = list
        guard case .loaded(let main, let names) = list, let at = picks.firstIndex(where: { $0.fullName == fullName })
        else { return }
        picks[at].githubDefault = main
        if picks[at].branch.isEmpty { picks[at].branch = main }
        let base = (preferredBase ?? "").trimmingCharacters(in: .whitespaces)
        if !base.isEmpty, base != main, names.contains(base), picks[at].branch == main { picks[at].branch = base }
    }

    /// Takes repos out of the picks (those Add Repo… already added before a refusal).
    mutating func drop(_ fullNames: [String]) {
        picks.removeAll { fullNames.contains($0.fullName) }
        name = Self.name(from: picks.map(\.fullName))
    }

    /// The picked repos whose branches haven't been asked for yet.
    var branchesToLoad: [String] { picks.map(\.fullName).filter { branchLists[$0] == nil } }

    /// The repos a search shows: every word in the full name.
    func matches(_ repos: [GitHubRepo]) -> [GitHubRepo] {
        guard case .search(let text) = reading else { return [] }
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        return repos.filter { repo in words.allSatisfy { repo.fullName.lowercased().contains($0) } }
    }

    /// The listed matches first, then the searched ones not listed already.
    static func merge(_ listed: [GitHubRepo], _ searched: [GitHubRepo]) -> [GitHubRepo] {
        var seen = Set(listed.map { $0.fullName.lowercased() })
        return listed + searched.filter { seen.insert($0.fullName.lowercased()).inserted }
    }

    /// "a", "a and b", "a, b and c".
    static func list(_ names: [String]) -> String {
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    /// Why Add Repo… stopped part-way: what went in, then the repo that didn't and why.
    static func partlyAdded(_ added: [String], failed: String, why: String) -> String {
        let head = added.isEmpty ? "" : "Added \(list(added)). "
        return "\(head)\(failed) wasn't added: \(why)"
    }

    /// The create request: the name and each repo with its branch (left out when empty).
    var request: Operations.CreateProject.Input.Body.JsonPayload {
        .init(name: trimmedName, repos: picks.map(\.request))
    }

    // MARK: Reading the field

    /// https://github.com/o/r, ssh://git@github.com/o/r and git@github.com:o/r, each with or without ".git".
    private static var gitHubLink: Regex<(Substring, Substring, Substring)> {
        /^(?:https?:\/\/|ssh:\/\/git@|git@)?(?:www\.)?github\.com[\/:]([\w.-]+)\/([\w.-]+?)(?:\.git)?\/?$/
            .ignoresCase()
    }
    private static var otherLink: Regex<Substring> { /^(?:www\.)?[\w-]+\.[a-z]{2,}\//.ignoresCase() }

    /// A search, a good GitHub link, or a link that cannot work (with the reason and the fix).
    static func read(_ text: String) -> Query {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        let looksLikeLink =
            lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.contains("github.com")
            || t.firstMatch(of: otherLink) != nil
        guard looksLikeLink else { return .search(t) }
        if let match = t.wholeMatch(of: gitHubLink) { return .link("\(match.1)/\(match.2)") }
        if !lower.contains("github.com") {
            return .bad("Only GitHub links work for now. Paste a link like github.com/owner/repo.")
        }
        return .bad("That link has no repo name. Paste a link like github.com/owner/repo.")
    }

    // MARK: The name

    /// The project's name from its repos: their shared prefix (ledger-api + ledger-web = "Ledger"), else the first
    /// repo's name, in title case.
    static func name(from fullNames: [String]) -> String {
        let names = fullNames.map { String($0.split(separator: "/").last ?? "") }
        guard var prefix = names.first else { return "" }
        for name in names.dropFirst() { while !name.hasPrefix(prefix) { prefix.removeLast() } }
        while let last = prefix.last, "-_.".contains(last) { prefix.removeLast() }
        return titleCase(names.count > 1 && prefix.count > 2 ? prefix : names[0])
    }

    /// "ledger-api" → "Ledger Api".
    static func titleCase(_ text: String) -> String {
        text.split(whereSeparator: { "-_.".contains($0) })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}
