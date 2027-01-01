import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// The project's AI Sessions (the mockup's `sessionsPage`): each one as a ledger of what it produced, repo by repo, its
/// pull requests, its cost and when it last changed. Narrow windows keep the title and the time.
struct ProjectSessionsPage: View {
    let project: Project
    let narrow: Bool
    @Environment(ProjectsModel.self) private var model
    @Environment(\.corePalette) private var palette
    @State private var filter = Filter.all
    /// Settings → AI Sessions → Show tokens and cost.
    @AppStorage(Prefs.showUsage) private var showUsage: Bool

    enum Filter: Hashable, Sendable { case all, needsYou, working, done }

    var body: some View {
        let all = model.sessions(of: project.id).filter { $0.archived != true }
        let list = all.filter(matches)
        CoreIsland("AI Sessions", count: all.count, fill: true) {
            CoreTabs(
                "Show",
                tabs: [
                    CoreTab(.all, "All"), CoreTab(.needsYou, "Needs You"), CoreTab(.working, "Working"),
                    CoreTab(.done, "Done"),
                ], selection: $filter)
        } content: {
            if list.isEmpty {
                CoreIslandNote(
                    all.isEmpty ? "No AI Sessions yet. Start one from the field above." : "No AI Sessions here.")
            }
            ForEach(list) { session in
                WorkRow(title: session.title) {
                    StatusDot(color: palette.tone(session.phase.tone))
                } sub: {
                    Text(
                        [session.phaseLabel, model.stores.agentName(session), session.branch].compactMap { $0 }
                            .joined(separator: " · "))
                } trailing: {
                    columns(session)
                } actions: {
                    CoreIconButton(symbol: "arrow.up.right.square", label: "Open this AI Session") {
                        model.openSession(session.id)
                    }
                }
                .onTapGesture(count: 2) { model.openSession(session.id) }
            }
        }
    }

    /// The ledger's columns on the right: repos changed, pull requests, cost, updated.
    private func columns(_ session: Session) -> some View {
        HStack(spacing: Space.s4) {
            if !narrow {
                HStack(spacing: Space.s1) {
                    if session.repoNames.isEmpty {
                        Text("No changes").foregroundStyle(GlassInk.tertiary)
                    }
                    ForEach(session.repoNames, id: \.self) { SmallChip(name: $0, help: $0) }
                }
                .frame(width: Columns.repos, alignment: .leading)
                PullRequestChips(prs: session.pullRequests, multi: project.repoList.count > 1)
                    .frame(width: Columns.prs, alignment: .leading)
                Text(showUsage ? (session.usage.costUsd ?? 0).formatted(.currency(code: "USD")) : "")
                    .monospacedDigit()
                    .frame(width: Columns.cost, alignment: .trailing)
            }
            Text(SessionRow.ago(session.updatedAt, now: .now)).monospacedDigit()
                .frame(width: Columns.updated, alignment: .trailing)
        }
        .coreFont(size: MacTextSize.detail)
        .foregroundStyle(GlassInk.secondary)
    }

    private func matches(_ s: Session) -> Bool {
        switch filter {
        case .all: true
        case .needsYou: s.needsYou
        case .working: s.phase == .working
        case .done: s.phase == .done || s.phase == .ready
        }
    }
}

/// Branches & Pull Requests (the mockup's `branchesPage`): one row per branch per repo, filtered by repo and by kind.
/// Stale branches can be picked and deleted together (Delete Branches… names the count first); a branch an AI Session
/// has, or the repo's default branch, can never be picked.
struct ProjectBranchesPage: View {
    let project: Project
    let narrow: Bool
    @Environment(ProjectsModel.self) private var model
    @State private var repo = "all"
    @State private var kind = Kind.all
    /// Settings → Projects → Stale branches, observed so a change shows at once.
    @AppStorage(Prefs.staleDays) private var staleDays: Int

    enum Kind: Hashable, Sendable { case all, pullRequests, stale }

    private struct Item: Identifiable {
        var id: String { "\(repo)/\(name)" }
        let repo: String
        let name: String
        let at: Date?
        let pr: RepoFacts.OpenPullRequestsPayloadPayload?
        /// Its pull request was merged: the branch may go.
        let merged: Int?
        let stale: StaleBranch?
        let inSession: Bool

        /// Stale or merged, and no live AI Session has it (the mockup's `delBranch`).
        var deletable: Bool { !inSession && (stale != nil || merged != nil) }
    }

    var body: some View {
        let facts = model.repoFacts[project.id]
        let stale = StaleBranch.all(facts, project: project, now: .now, after: Prefs.clampedStale(staleDays))
        let items = items(facts, stale: stale).filter {
            (repo == "all" || $0.repo == repo)
                && (kind == .all || (kind == .pullRequests ? $0.pr != nil || $0.merged != nil : $0.stale != nil))
        }
        let picked = stale.filter { model.page.picked.contains($0.id) }
        CoreIsland("Branches & Pull Requests", fill: true) {
            if !picked.isEmpty {
                Button(picked.count == 1 ? "Delete 1 Branch…" : "Delete \(picked.count) Branches…") {
                    model.page.pulseDelete = false
                    model.page.confirmingDelete = true
                }
                .buttonStyle(CoreButtonStyle(.quietDanger, size: .small))
                .fixedSize()
                .help("Delete the picked branches on GitHub")
            }
            if project.repoList.count > 1 {
                if narrow {
                    // Too narrow for the tabs: the same choice as a dropdown.
                    CoreSelect(
                        nil, selection: $repo,
                        options: [CoreSelectOption("all", "All Repos")]
                            + project.repoList.map { CoreSelectOption($0.name, $0.name) }
                    )
                    .fixedSize()
                    .help("Show one repo's branches")
                } else {
                    CoreTabs(
                        "Repo",
                        tabs: [CoreTab("all", "All Repos")] + project.repoList.map { CoreTab($0.name, $0.name) },
                        selection: $repo)
                }
            }
            CoreTabs(
                "Show",
                tabs: [
                    CoreTab(.all, "All"), CoreTab(.pullRequests, narrow ? "With PRs" : "With Pull Requests"),
                    CoreTab(.stale, "Stale", count: stale.isEmpty ? nil : "\(stale.count)"),
                ], selection: $kind)
        } content: {
            if facts == nil { CoreIslandNote("Asking GitHub for the branches…") }
            ForEach((facts?.repos ?? []).filter { $0.fetchState == .cantFetch }, id: \.repo) { repo in
                CoreIslandNote("Core can't fetch \(repo.repo): \(repo.reason ?? "GitHub didn't answer.")")
            }
            if facts != nil && items.isEmpty { CoreIslandNote("No branches here.") }
            ForEach(items) { item in row(item) }
        }
    }

    private func row(_ item: Item) -> some View {
        let session = model.sessions(of: project.id).first { $0.made(item.name, in: item.repo) }
        let multi = project.repoList.count > 1
        return HStack(spacing: Space.s2) {
            if let stale = item.stale {
                let on = model.page.picked.contains(stale.id)
                Button {
                    if on { model.page.picked.remove(stale.id) } else { model.page.picked.insert(stale.id) }
                } label: {
                    CoreCheckMark(on: on)
                }
                .buttonStyle(.plain)
                .help(on ? "Leave \(item.name) out" : "Pick \(item.name) to delete")
                .accessibilityLabel("Delete \(item.name)")
                .accessibilityAddTraits(on ? .isSelected : [])
            } else {
                Color.clear.frame(width: Space.s4, height: Space.s4)
            }
            HereRow(
                project: project, focus: StartFocus(repo: item.repo, branch: item.name, pr: item.pr?.number),
                title: item.name
            ) {
                IconTile("arrow.triangle.branch", hue: .faint, size: MacSize.controlMd)
            } sub: {
                HStack(spacing: Space.s1) {
                    if multi { SmallChip(name: item.repo, help: item.repo) }
                    Text(sub(item, session: session))
                }
            } trailing: {
                Group {
                    if let pr = item.pr {
                        PullRequestChips(
                            prs: [SessionPullRequest(repo: nil, number: pr.number, checks: pr.checks)], multi: false)
                    } else if let merged = item.merged {
                        Label("#\(merged)", systemImage: "arrow.triangle.merge")
                            .coreFont(size: MacTextSize.detail, weight: .medium)
                            .help("Pull request #\(merged) was merged")
                    } else if item.stale != nil {
                        SmallChip(name: "Stale", help: "No commits in over \(Prefs.clampedStale(staleDays)) days")
                    } else if !narrow {
                        Text("No pull request").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    }
                }
                .foregroundStyle(GlassInk.secondary)
                .frame(width: Columns.prs, alignment: .leading)
                if !narrow {
                    Text(item.stale.map { "\($0.days) days" } ?? item.at.map { SessionRow.ago($0, now: .now) } ?? "")
                        .coreFont(size: MacTextSize.detail).monospacedDigit().foregroundStyle(GlassInk.secondary)
                        .frame(width: Columns.updated, alignment: .trailing)
                }
            } link: {
                item.pr.flatMap { URL(string: $0.url) }
                    ?? BranchWords.url(project: project, repo: item.repo, branch: item.name)
            } delete: {
                item.deletable ? { delete(item) } : nil
            }
        }
    }

    /// The trash on a stale or merged branch: gone at once; the toast's Undo (⌘Z) makes it again at its last commit.
    private func delete(_ item: Item) {
        model.page.picked.remove(item.id)
        Task { await model.deleteBranches([BranchName(repo: item.repo, name: item.name)], in: project) }
    }

    private func sub(_ item: Item, session: Session?) -> String {
        if let session {
            return "\(session.phaseLabel) · made by “\(session.title)” · \(model.stores.agentName(session))"
        }
        let last = BranchWords.line(session: nil, lastCommit: item.at)
        return "No AI Session · \(last.prefix(1).lowercased() + last.dropFirst())"
    }

    /// Every branch of every repo that answered, the branches committed to last first; the default branch leaves.
    private func items(_ facts: ProjectFacts?, stale: [StaleBranch]) -> [Item] {
        let defaults = Dictionary(project.repoList.map { ($0.name, $0.defaultBranch) }, uniquingKeysWith: { a, _ in a })
        let staleByID = Dictionary(stale.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let gone = model.page.gone
        return (facts?.repos ?? []).filter { $0.fetchState == .ok }.flatMap { repo in
            repo.branches.filter {
                $0.name != (defaults[repo.repo] ?? nil) ?? "main" && !gone.contains("\(repo.repo)/\($0.name)")
            }
            .map { branch in
                let pr = repo.openPullRequests.first { $0.branch == branch.name }
                return Item(
                    repo: repo.repo, name: branch.name, at: branch.lastCommitAt, pr: pr,
                    merged: pr == nil ? repo.mergedPullRequests?.first { $0.branch == branch.name }?.number : nil,
                    stale: staleByID["\(repo.repo)/\(branch.name)"], inSession: branch.inSession)
            }
        }
        .sorted { ($0.at ?? .distantPast) > ($1.at ?? .distantPast) }
    }
}

private enum Columns {
    static let repos: CGFloat = 132
    static let prs: CGFloat = 160
    static let cost: CGFloat = 64
    static let updated: CGFloat = 80
}
