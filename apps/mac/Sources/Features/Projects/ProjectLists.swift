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
/// Each row says whether its work is safe (merged, or which commits only it has). A branch that may go (merged or
/// stale, and no AI Session has it) can be ticked and deleted with the others; nothing is ticked until the person
/// ticks it, and Delete Branches… counts only the ticked rows on screen (2027-01-01 walk: four arrived ticked from a
/// Pulse card that was closed, and the button counted branches the filter hid).
struct ProjectBranchesPage: View {
    let project: Project
    let narrow: Bool
    @Environment(ProjectsModel.self) private var model
    @State private var repo = "all"
    /// Settings → Projects → Stale branches, observed so a change shows at once.
    @AppStorage(Prefs.staleDays) private var staleDays: Int

    var body: some View {
        let facts = model.repoFacts[project.id]
        let kind = model.page.branchKind
        let stale = StaleBranch.all(facts, project: project, now: .now, after: Prefs.clampedStale(staleDays))
        let items = BranchItem.all(facts, project: project, stale: stale, gone: model.page.gone).filter {
            (repo == "all" || $0.repo == repo)
                && (kind == .all || (kind == .pullRequests ? $0.pr != nil || $0.merged != nil : $0.stale != nil))
        }
        let picked = items.filter { $0.deletable && model.page.picked.contains($0.id) }
        let staleHere = items.filter { $0.stale != nil && $0.deletable }
        CoreIsland("Branches & Pull Requests", fill: true) {
            if narrow {
                // A third of the screen keeps the title whole: the filters go under it, the actions into the menu.
                CoreDropdown(items: more(picked, stale: staleHere)) {
                    Image(systemName: "ellipsis").coreFont(size: MacTextSize.body, weight: .medium)
                        .foregroundStyle(GlassInk.secondary)
                        .frame(width: MacSize.controlMd, height: MacSize.controlMd)
                        .contentShape(coreShape(Radius.control))
                }
                .help("More: Select Stale, Delete Branches")
                .accessibilityLabel("More")
            } else {
                if !picked.isEmpty {
                    Button(Self.deleteTitle(picked.count)) { confirm(picked) }
                        .buttonStyle(CoreButtonStyle(.quietDanger, size: .small))
                        .fixedSize()
                        .help("Delete the ticked branches on GitHub")
                } else if kind == .stale, !staleHere.isEmpty {
                    Button("Select Stale") { tick(staleHere) }
                        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                        .fixedSize()
                        .help("Tick every stale branch on screen")
                }
                filters(stale: stale.count)
            }
        } content: {
            if narrow { HStack(spacing: Space.s2) { filters(stale: stale.count) }.padding(.bottom, Space.s2) }
            if facts == nil { CoreIslandNote("Asking GitHub for the branches…") }
            ForEach((facts?.repos ?? []).filter { $0.fetchState == .cantFetch }, id: \.repo) { repo in
                CoreIslandNote("Core can't fetch \(repo.repo): \(repo.reason ?? "GitHub didn't answer.")")
            }
            if facts != nil && items.isEmpty { CoreIslandNote("No branches here.") }
            ForEach(items) { item in row(item) }
        }
    }

    /// The repo menu, with whole names (as tabs, five repos read "A U U U U"), and which branches show.
    @ViewBuilder private func filters(stale: Int) -> some View {
        if project.repoList.count > 1 {
            CoreSelect(
                nil, selection: $repo,
                options: [CoreSelectOption("all", "All Repos")]
                    + project.repoList.map { CoreSelectOption($0.name, $0.name) }
            )
            .fixedSize()
            .help("Show one repo's branches")
        }
        CoreTabs(
            "Show",
            tabs: [
                CoreTab(BranchKind.all, "All"), CoreTab(.pullRequests, narrow ? "With PRs" : "With Pull Requests"),
                CoreTab(.stale, "Stale", count: stale == 0 ? nil : "\(stale)"),
            ], selection: Bindable(model).page.branchKind)
    }

    private func more(_ picked: [BranchItem], stale: [BranchItem]) -> [CoreDropdownItem] {
        [
            CoreDropdownItem("Select Stale", symbol: "checkmark", enabled: !stale.isEmpty) { tick(stale) },
            CoreDropdownItem(
                picked.isEmpty ? "Delete Branches…" : Self.deleteTitle(picked.count), symbol: "trash",
                destructive: true, enabled: !picked.isEmpty
            ) { confirm(picked) },
        ]
    }

    static func deleteTitle(_ count: Int) -> String { count == 1 ? "Delete 1 Branch…" : "Delete \(count) Branches…" }

    private func tick(_ items: [BranchItem]) { model.page.picked.formUnion(items.map(\.id)) }

    /// Asks about the ticked rows on screen only: a tick the filter hides is dropped, not deleted unseen.
    private func confirm(_ picked: [BranchItem]) {
        model.page.picked = Set(picked.map(\.id))
        model.page.confirmingDelete = true
    }

    private func row(_ item: BranchItem) -> some View {
        let session = model.sessions(of: project.id).first { $0.made(item.name, in: item.repo) }
        let multi = project.repoList.count > 1
        let age = item.stale.map { "\($0.days) days" } ?? item.at.map { SessionRow.ago($0, now: .now) } ?? ""
        return HStack(spacing: Space.s2) {
            if item.deletable {
                let on = model.page.picked.contains(item.id)
                Button {
                    if on { model.page.picked.remove(item.id) } else { model.page.picked.insert(item.id) }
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
                title: item.name, actions: narrow ? .menuOnly : .aligned
            ) {
                IconTile("arrow.triangle.branch", hue: .faint, size: MacSize.controlMd)
            } sub: {
                HStack(spacing: Space.s1) {
                    if multi { SmallChip(name: item.repo, help: item.repo) }
                    // Narrow, the second line carries what the columns did: the state and the age.
                    if narrow {
                        // The repo's name gives way first: the state and the age are what the row is read for.
                        state(item).fixedSize().layoutPriority(1)
                        Text("· \(age)").monospacedDigit().fixedSize().layoutPriority(1)
                    } else {
                        Text(sub(item, session: session))
                    }
                }
            } trailing: {
                if !narrow {
                    state(item).frame(width: Columns.state, alignment: .leading)
                    Text(age).coreFont(size: MacTextSize.detail).monospacedDigit().foregroundStyle(GlassInk.secondary)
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

    /// Whether the branch's work is safe: its pull request and checks, merged, which commits only it has, or no
    /// pull request.
    @ViewBuilder private func state(_ item: BranchItem) -> some View {
        Group {
            if let pr = item.pr {
                PullRequestChips(
                    prs: [SessionPullRequest(repo: nil, number: pr.number, checks: pr.checks)], multi: false)
            } else if let merged = item.merged {
                Label("Merged in #\(merged)", systemImage: "arrow.triangle.merge")
                    .help("Its pull request was merged: nothing is lost by deleting it")
            } else if item.ahead == 0 {
                Label("No commits of its own", systemImage: "checkmark")
                    .help("Every commit on it is also on the default branch: nothing is lost by deleting it")
            } else if item.stale != nil, let ahead = item.ahead {
                Label("Not merged · \(BranchItem.commits(ahead))", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(GlassInk.primary)
                    .help("\(BranchItem.commits(ahead)) \(ahead == 1 ? "exists" : "exist") only on this branch")
            } else if item.stale != nil {
                SmallChip(name: "Stale", help: "No commits in over \(Prefs.clampedStale(staleDays)) days")
            } else {
                Text("No pull request").fontWeight(.regular).foregroundStyle(GlassInk.tertiary)
            }
        }
        .coreFont(size: MacTextSize.detail, weight: .medium)
        .foregroundStyle(GlassInk.secondary)
        .lineLimit(1)
    }

    /// The trash on a branch that may go: gone at once; the toast's Undo (⌘Z) makes it again at its last commit.
    private func delete(_ item: BranchItem) {
        model.page.picked.remove(item.id)
        Task { await model.deleteBranches([BranchName(repo: item.repo, name: item.name)], in: project) }
    }

    private func sub(_ item: BranchItem, session: Session?) -> String {
        if let session {
            return "\(session.phaseLabel) · made by “\(session.title)” · \(model.stores.agentName(session))"
        }
        let last = BranchWords.line(session: nil, lastCommit: item.at)
        return "No AI Session · \(last.prefix(1).lowercased() + last.dropFirst())"
    }
}

private enum Columns {
    static let repos: CGFloat = 132
    static let prs: CGFloat = 160
    /// A branch's state: "Not merged · 12 commits" with its symbol.
    static let state: CGFloat = 200
    static let cost: CGFloat = 64
    static let updated: CGFloat = 80
}
