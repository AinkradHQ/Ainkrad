import AinkradKit
import AinkradUI
import SwiftUI

/// One thing a new AI Session can start on, in the picker: a repo's open pull request or one of its branches.
struct StartChoice: Equatable, Identifiable {
    var id: String { "\(focus.repo ?? "")/\(focus.pr.map { "#\($0)" } ?? focus.branch ?? "")" }
    let focus: StartFocus
    /// "#7 Add facts", or "feat/cache".
    let title: String
    /// The pull request's branch, and the repo in a project of several; or why it can't be picked.
    let note: String?
    let enabled: Bool

    /// Where a session on no picked branch starts: "main", each repo's base when they differ ("api development,
    /// web main"), or "the default branch" when none is known.
    static func baseTitle(_ repos: [Components.Schemas.ProjectRepo]) -> String {
        let names = Set(repos.map(\.startsFrom))
        if names.count == 1 { return (names.first ?? nil) ?? "the default branch" }
        guard !repos.isEmpty else { return "the default branch" }
        return repos.map { "\($0.name) \($0.startsFrom ?? "default branch")" }.joined(separator: ", ")
    }

    /// Each repo's open pull requests, newest first, then the `most` branches committed to last: never the default
    /// or base branch (a session starts on the base anyway) and never a branch twice
    /// (a pull request's branch is the pull request).
    /// One a live AI Session is on can't be picked: two agents on one branch commit under each other's feet.
    static func all(_ facts: ProjectFacts?, project: Project, most: Int = 8) -> [StartChoice] {
        let repos = project.repoList
        let multi = repos.count > 1
        return (facts?.repos ?? []).filter { $0.fetchState == .ok }.flatMap { repo -> [StartChoice] in
            let found = repos.first { $0.name == repo.repo }
            let taken = Set(repo.branches.filter(\.inSession).map(\.name))
            let note = { (branch: String, words: String?) -> String? in
                if taken.contains(branch) { return "An AI Session is on it" }
                return [words, multi ? repo.repo : nil].compactMap { $0 }.joined(separator: " · ").nonEmpty
            }
            let prs = repo.openPullRequests.filter { $0.fromFork != true }.sorted { $0.createdAt > $1.createdAt }
            let branches = repo.branches.filter { branch in
                branch.name != found?.defaultBranch && branch.name != found?.base
                    && !prs.contains { $0.branch == branch.name }
            }
            return prs.map {
                StartChoice(
                    focus: StartFocus(repo: repo.repo, branch: $0.branch, pr: $0.number),
                    title: "#\($0.number) \($0.title)", note: note($0.branch, $0.branch),
                    enabled: !taken.contains($0.branch))
            }
                + branches.prefix(most).map {
                    StartChoice(
                        focus: StartFocus(repo: repo.repo, branch: $0.name), title: $0.name, note: note($0.name, nil),
                        enabled: !taken.contains($0.name))
                }
        }
    }
}

extension String {
    fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}

/// "starting from main ▾": the branch or pull request the next session goes on with, instead of each repo's base
/// branch. New AI Session said "starting from main" as plain words, with no way to pick another (2027-01-01 walk).
struct StartBranchPicker: View {
    let project: Project?
    @Environment(SessionsModel.self) private var model
    @Environment(ProjectsModel.self) private var projects

    var body: some View {
        let start = project.flatMap { model.draft.start(in: $0) }
        CoreQuietPicker(
            symbol: start?.symbol ?? "arrow.triangle.branch", title: title(start),
            help: "Pick a branch or an open pull request to go on with, instead of the base branch"
        ) {
            guard let project else { return [] }
            return [
                CoreDropdownItem(
                    defaultTitle, id: "default", symbol: "arrow.triangle.branch", checked: start == nil,
                    note: "Its own new branches"
                ) { model.draft.start = nil }
            ]
                + StartChoice.all(projects.repoFacts[project.id], project: project).map { choice in
                    CoreDropdownItem(
                        choice.title, id: choice.id, symbol: choice.focus.symbol, enabled: choice.enabled,
                        checked: choice.focus == start, note: choice.note
                    ) { model.draft.start = choice.focus }
                }
        }
        // The project's branches and pull requests, as the project's own page loads them (once per launch).
        .task(id: project?.id) { if let project { await projects.loadFacts(project.id) } }
    }

    private var defaultTitle: String { StartChoice.baseTitle(project?.repoList ?? []) }

    private func title(_ start: StartFocus?) -> String {
        guard let start else { return defaultTitle }
        let multi = (project?.repoList.count ?? 0) > 1
        let picked = (project?.repoList ?? []).filter { $0.name == start.repo }
        let name = start.pr.map { "#\($0)" } ?? start.branch ?? StartChoice.baseTitle(picked)
        return multi ? "\(name) in \(start.repo ?? "")" : name
    }
}
