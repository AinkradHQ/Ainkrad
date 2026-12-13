import AinkradKit
import Foundation

typealias GitHubRepo = Operations.ListGithubRepos.Output.Ok.Body.JsonPayloadPayload
typealias GitHubBranches = Operations.ListGithubBranches.Output.Ok.Body.JsonPayload

/// New Project while it is being filled in (Ahmed, 2026-12-12, the mockup's two-step sheet): 1) pick one or more repos,
/// by search or by a pasted GitHub link; 2) confirm the name, the machine and each repo's default branch.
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
    var runnerID: String?
    /// Each picked repo's branches by full name, kept while the sheet is open.
    var branchLists: [String: BranchList] = [:]
    /// Add Repo… on a project's page: the picked repos join this project instead of making a new one.
    var addingTo: String?

    /// The most repos a project holds (contracts: `POST /projects`).
    static let mostRepos = 10

    var reading: Query { Self.read(query) }
    var canContinue: Bool { !picks.isEmpty }
    var canCreate: Bool { !trimmedName.isEmpty && !picks.isEmpty }
    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    func isPicked(_ fullName: String) -> Bool { picks.contains { $0.fullName.lowercased() == fullName.lowercased() } }

    /// Adds a repo from the list, or takes it out when it is in already. A pasted link that was picked clears the field.
    mutating func toggle(_ repo: GitHubRepo) {
        toggle(Pick(fullName: repo.fullName, url: repo.cloneUrl, isPrivate: repo._private, branch: repo.defaultBranch))
    }

    /// Adds the repo the pasted link names; its branch is left for Core to fill from GitHub.
    mutating func pickLink(_ fullName: String) {
        toggle(Pick(fullName: fullName, url: "https://github.com/\(fullName)", isPrivate: false, branch: ""))
    }

    mutating func toggle(_ pick: Pick) {
        if let at = picks.firstIndex(where: { $0.fullName.lowercased() == pick.fullName.lowercased() }) {
            picks.remove(at: at)
        } else if picks.count < Self.mostRepos {
            picks.append(pick)
        }
        if case .link = reading { query = "" }
        name = Self.name(from: picks.map(\.fullName))
    }

    mutating func setBranch(_ branch: String, of fullName: String) {
        guard let at = picks.firstIndex(where: { $0.fullName == fullName }) else { return }
        picks[at].branch = branch
    }

    /// Keeps a repo's branches and picks its default branch when none is chosen yet (a pasted link's).
    mutating func keep(_ list: BranchList, of fullName: String) {
        branchLists[fullName] = list
        if case .loaded(let main, _) = list, let at = picks.firstIndex(where: { $0.fullName == fullName }),
            picks[at].branch.isEmpty
        {
            picks[at].branch = main
        }
    }

    /// The picked repos whose branches haven't been asked for yet.
    var branchesToLoad: [String] { picks.map(\.fullName).filter { branchLists[$0] == nil } }

    /// The repos a search shows: every word in the full name.
    func matches(_ repos: [GitHubRepo]) -> [GitHubRepo] {
        guard case .search(let text) = reading else { return [] }
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        return repos.filter { repo in words.allSatisfy { repo.fullName.lowercased().contains($0) } }
    }

    /// The create request: the name, the machine, and each repo with its branch (left out when empty).
    var request: Operations.CreateProject.Input.Body.JsonPayload {
        .init(
            name: trimmedName,
            repos: picks.map { pick in
                let branch = pick.branch.trimmingCharacters(in: .whitespaces)
                return .init(url: pick.url, defaultBranch: branch.isEmpty ? nil : branch)
            },
            runnerId: runnerID)
    }

    // MARK: Reading the field

    private static var gitHubLink: Regex<(Substring, Substring, Substring)> {
        /^(?:https?:\/\/)?(?:www\.)?github\.com\/([\w.-]+)\/([\w.-]+?)(?:\.git)?\/?$/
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
