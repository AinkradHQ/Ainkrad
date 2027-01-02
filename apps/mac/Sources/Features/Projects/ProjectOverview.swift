import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// The project's Overview (the mockup's islands): Now, Pull Requests & Branches, Pulse, the Timeline and Repos. Three
/// columns fit the window with each island scrolling on its own; two and one column scroll as a page. A project without
/// AI Sessions opens on the first one instead of Now.
struct ProjectOverview: View {
    let project: Project
    let layout: ProjectPage.Layout
    @Environment(ProjectsModel.self) private var model

    var body: some View {
        let fresh = model.sessions(of: project.id).isEmpty
        switch layout {
        case .three:
            VStack(spacing: Space.s3) {
                HStack(alignment: .top, spacing: Space.s3) {
                    if fresh {
                        FirstSession(project: project)
                    } else {
                        NowIsland(project: project, fill: true)
                        PullRequestsIsland(project: project, fill: true)
                    }
                    PulseIsland(project: project, fill: true).frame(width: ProjectLayout.side)
                }
                .frame(maxHeight: .infinity)
                HStack(alignment: .top, spacing: Space.s3) {
                    TimelineIsland(project: project)
                    ReposIsland(project: project, fill: true).frame(width: ProjectLayout.side)
                }
                .frame(height: ProjectLayout.timeline)
            }
        case .two, .one:
            ScrollView {
                VStack(spacing: Space.s3) {
                    if fresh {
                        FirstSession(project: project)
                    } else {
                        NowIsland(project: project, fill: false)
                    }
                    if layout == .two {
                        HStack(alignment: .top, spacing: Space.s3) {
                            if !fresh { PullRequestsIsland(project: project, fill: false) }
                            PulseIsland(project: project, fill: false)
                        }
                    } else {
                        PulseIsland(project: project, fill: false)
                        if !fresh { PullRequestsIsland(project: project, fill: false) }
                    }
                    TimelineIsland(project: project).frame(height: ProjectLayout.timeline)
                    ReposIsland(project: project, fill: false)
                }
            }
            .scrollIndicators(.automatic)
        }
    }
}

// MARK: Now

/// Now (the mockup's `nowIsl`): what needs you first, then what is working, then what is ready to review.
private struct NowIsland: View {
    let project: Project
    let fill: Bool
    @Environment(ProjectsModel.self) private var model
    @Environment(\.corePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let sessions = model.sessions(of: project.id).filter { $0.archived != true }
        let need = sessions.filter(\.needsYou)
        let working = sessions.filter { $0.phase == .working }
        let ready = sessions.filter { $0.phase == .ready }
        let summary = [
            need.isEmpty ? nil : "\(need.count) needs you", working.isEmpty ? nil : "\(working.count) working",
        ]
        .compactMap { $0 }.joined(separator: " · ")
        CoreIsland("Now", subtitle: summary, fill: fill) {
            Button("All AI Sessions") { model.page.section = .sessions }
                .buttonStyle(CoreButtonStyle(.plain, size: .small))
                .help("Every AI Session of this project (⌘2)")
        } content: {
            if need.isEmpty && working.isEmpty && ready.isEmpty {
                CoreIslandNote(
                    "Nothing is running. Start an AI Session from the field above, or from any repo, branch or pull request."
                )
            }
            group("Needs you", need, caution: true) { session in
                if session.pendingAsk != nil {
                    AnswerToggle(key: "\(session.id) now")
                } else {
                    Button(session.phase == .asks ? "Answer…" : "Open") { model.openSession(session.id) }
                        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                        .help(
                            session.phase == .asks ? "Open it to answer its question" : "Open it to see what it needs")
                }
            }
            group("Working", working, caution: false) { session in
                CoreIconButton(symbol: "arrow.up.right.square", label: "Open this AI Session") {
                    model.openSession(session.id)
                }
            }
            group("Ready to review", ready, caution: false) { session in
                CoreIconButton(symbol: "archivebox", label: "Archive: reviewed, take it off this list") {
                    Task { await model.archive(session.id) }
                }
                Button("Review") { model.reviewSession(session.id) }.buttonStyle(
                    CoreButtonStyle(.secondary, size: .small)
                )
                .help("Open it with what it changed beside it")
            }
        }
    }

    @ViewBuilder private func group<A: View>(
        _ title: String, _ list: [Session], caution: Bool, @ViewBuilder action: @escaping (Session) -> A
    ) -> some View {
        if !list.isEmpty {
            GroupLabel(title, count: list.count, caution: caution)
            ForEach(list) { session in
                WorkRow(title: session.title, showsActions: true) {
                    StatusDot(color: palette.tone(session.phase.tone))
                } sub: {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(line(session)).lineLimit(1)
                        if session.state.isRunning { CoreBusyBar().frame(width: Space.s8 * 7) }
                        if session.phase == .ready, !session.pullRequests.isEmpty {
                            PullRequestChips(prs: session.pullRequests, multi: project.repoList.count > 1)
                        }
                    }
                } actions: {
                    action(session)
                }
                // The whole row opens it: a double click was the only way in besides the small button (2027-01-01 walk).
                .onTapGesture { model.openSession(session.id) }
                .task(id: session.id) { if session.state.isRunning { await model.openThread(session.id) } }
                // Just started here: lit for a moment (C7); Reduce Motion drops the fade, not the light.
                .background(
                    model.page.fresh == session.id ? palette.accent.fill.opacity(Fresh.opacity) : .clear,
                    in: coreShape(Radius.control)
                )
                .animation(reduce ? nil : Motion.out(Motion.ui), value: model.page.fresh)
                if model.page.answering == "\(session.id) now" {
                    AnswerChoices(session: session, numbered: true).padding(.leading, Space.s6)
                }
            }
        }
    }

    /// "Claude · all repos · feat/cache · waiting 22 min".
    private func line(_ s: Session) -> String {
        let where_ = s.reposWords(of: project.repoList.count)
        let when = SessionRow.ago(s.updatedAt, now: .now)
        let ago = s.needsYou ? "waiting \(BranchWords.span(s.updatedAt))" : when
        // A working row leads with the step it is on, once its thread is loaded (the mockup's live step).
        let step = s.state.isRunning ? model.stores.histories[s.id]?.steps.last.map(StepText.title) : nil
        // Ready, on a branch, and nothing on GitHub to review yet: the row says so.
        let unopened = s.phase == .ready && s.branch != nil && s.pullRequests.isEmpty ? "no pull request yet" : nil
        // What it needs leads its row: "Blocked: Its account is at its usage limit…".
        let needs = s.need.flatMap { need in need.kind.map { "\($0): \(need.line)" } }
        return [needs, step, model.stores.agentName(s), where_, s.branch, unopened, ago].compactMap { $0 }
            .joined(separator: " · ")
    }
}

private enum Fresh {
    static let opacity: Double = 0.22
}

/// "#41 tiles  #88 web": a session's pull requests, each with its repo when the project has several.
struct PullRequestChips: View {
    let prs: [SessionPullRequest]
    let multi: Bool
    @Environment(\.corePalette) private var palette

    var body: some View {
        HStack(spacing: Space.s2) {
            ForEach(prs.indices, id: \.self) { i in
                let checks = prs[i].checks.map { CheckWords($0) }
                HStack(spacing: Space.s1) {
                    Image(systemName: "arrow.triangle.pull").foregroundStyle(GlassInk.live).accessibilityHidden(true)
                    // The number stays whole in a tight row ("#2" was clipped to "#:"); the repo chip gives way.
                    Text("#\(prs[i].number)").foregroundStyle(GlassInk.primary).fixedSize()
                    if multi, let repo = prs[i].repo { SmallChip(name: repo, help: repo) }
                    // Its checks as a mark in their tone; the words are its tooltip and what VoiceOver reads.
                    if let checks {
                        Image(systemName: checks.symbol).foregroundStyle(palette.tone(checks.tone))
                            .accessibilityLabel(checks.label)
                    }
                }
                .help(
                    checks.map { "Pull request #\(prs[i].number): \($0.sentence)" } ?? "Pull request #\(prs[i].number)")
            }
        }
        .coreFont(size: MacTextSize.detail, weight: .medium)
    }
}

// MARK: Pull requests and branches

/// Pull Requests & Branches (the mockup's `prsIsl`): every open pull request of every repo, then the branches committed to
/// last; each row starts an AI Session focused on it, in a field that opens under it.
private struct PullRequestsIsland: View {
    let project: Project
    let fill: Bool
    @Environment(ProjectsModel.self) private var model
    @Environment(\.corePalette) private var palette

    var body: some View {
        let facts = model.repoFacts[project.id]
        let multi = project.repoList.count > 1
        let prs = (facts?.repos ?? []).flatMap { r in r.openPullRequests.map { (repo: r.repo, pr: $0) } }
            .sorted { $0.pr.createdAt > $1.pr.createdAt }
        let branches = recentBranches(facts)
        CoreIsland("Pull Requests & Branches", fill: fill) {
            Button("See All") { model.page.section = .branches }.buttonStyle(CoreButtonStyle(.plain, size: .small))
                .help("Every branch and pull request (⌘3)")
        } content: {
            if facts == nil {
                CoreIslandNote("Asking GitHub for pull requests and branches…")
            } else {
                GroupLabel("Open pull requests", count: prs.count, caution: false)
                if prs.isEmpty { CoreIslandNote("No open pull requests.") }
                ForEach(prs, id: \.pr.url) { item in
                    let focus = StartFocus(repo: item.repo, branch: item.pr.branch, pr: item.pr.number)
                    HereRow(project: project, focus: focus, title: "#\(item.pr.number) \(item.pr.title)") {
                        IconTile("arrow.triangle.pull", hue: .faint, size: MacSize.controlMd)
                    } sub: {
                        HStack(spacing: Space.s1) {
                            if multi { SmallChip(name: item.repo, help: item.repo) }
                            Text("\(item.pr.branch) · \(SessionRow.ago(item.pr.createdAt, now: .now))")
                            if item.pr.draft { Text("· draft") }
                            if let checks = item.pr.checks.map({ CheckWords($0) }) {
                                Text("· \(checks.sentence)").foregroundStyle(palette.tone(checks.tone))
                            }
                        }
                    } link: {
                        URL(string: item.pr.url)
                    }
                }
                if !branches.isEmpty { GroupLabel("Recent branches", count: nil, caution: false) }
                ForEach(branches, id: \.id) { item in
                    let session = model.sessions(of: project.id).first { $0.made(item.name, in: item.repo) }
                    HereRow(
                        project: project, focus: StartFocus(repo: item.repo, branch: item.name), title: item.name
                    ) {
                        IconTile("arrow.triangle.branch", hue: .faint, size: MacSize.controlMd)
                    } sub: {
                        HStack(spacing: Space.s1) {
                            if multi { SmallChip(name: item.repo, help: item.repo) }
                            Text(BranchWords.line(session: session, lastCommit: item.at))
                        }
                    } link: {
                        BranchWords.url(project: project, repo: item.repo, branch: item.name)
                    }
                }
            }
        }
    }

    private struct Recent: Identifiable {
        var id: String { "\(repo)/\(name)" }
        let repo: String
        let name: String
        let at: Date?
    }

    /// The four branches committed to last, across repos, leaving each repo's default branch out.
    private func recentBranches(_ facts: ProjectFacts?) -> [Recent] {
        let defaults = Dictionary(project.repoList.map { ($0.name, $0.defaultBranch) }, uniquingKeysWith: { a, _ in a })
        return (facts?.repos ?? []).flatMap { repo in
            repo.branches.filter { $0.name != (defaults[repo.repo] ?? nil) ?? "main" }
                .map { Recent(repo: repo.repo, name: $0.name, at: $0.lastCommitAt) }
        }
        .sorted { ($0.at ?? .distantPast) > ($1.at ?? .distantPast) }
        .prefix(Self.recent).map { $0 }
    }

    static let recent = 4
}

/// How a branch row speaks of itself.
enum BranchWords {
    /// "Working · Speed up route search" for a session's branch, else "Last commit 34 days ago".
    static func line(session: Session?, lastCommit: Date?) -> String {
        if let session { return "\(session.phaseLabel) · \(session.title)" }
        guard let lastCommit else { return "No commits yet" }
        return "Last commit \(ago(lastCommit))"
    }

    /// "4 min ago", "yesterday", "just now", "on 10 Dec": for the middle of a sentence.
    static func ago(_ date: Date, now: Date = .now) -> String {
        let short = SessionRow.ago(date, now: now)
        if short == "now" { return "just now" }
        if short == "Yesterday" { return "yesterday" }
        return short.hasSuffix("min") || short.hasSuffix(" h") || short.hasSuffix("days")
            ? "\(short) ago" : "on \(short)"
    }

    /// "22 min", "3 days", "a day": how long something has waited.
    static func span(_ since: Date, now: Date = .now) -> String {
        let short = SessionRow.ago(since, now: now)
        if short == "now" { return "under a minute" }  // "waiting a moment" read as vague (2026-12-25 walk)
        if short == "Yesterday" { return "a day" }
        if short.hasSuffix("min") || short.hasSuffix(" h") || short.hasSuffix("days") { return short }
        return "over a week"
    }

    /// The branch on GitHub, for a GitHub repo.
    static func url(project: Project, repo: String, branch: String) -> URL? {
        guard let full = project.repoList.first(where: { $0.name == repo }).map({ Project.fullName($0.repoUrl) }) else {
            return nil
        }
        return URL(string: "https://github.com/\(full)/tree/\(branch)")
    }
}

// MARK: Repos

/// Repos (the mockup's `reposIsl`): each repo with its default branch and last commit, what it is written in and how
/// busy it is, or why Core can't fetch it. Start from here points the header's field at the repo.
private struct ReposIsland: View {
    let project: Project
    let fill: Bool
    @Environment(ProjectsModel.self) private var model
    @State private var refreshing = false

    var body: some View {
        let facts = model.repoFacts[project.id]
        let repos = project.repoList
        CoreIsland(repos.count == 1 ? "Repo" : "Repos", count: repos.count, fill: fill) {
            CoreIconButton(symbol: "arrow.clockwise", label: "Ask GitHub again for the repos' facts") {
                refreshing = true
                Task {
                    await model.refreshFacts(project.id)
                    refreshing = false
                }
            }
            .disabled(refreshing)
            Button {
                model.startAddRepo(project)
            } label: {
                Label("Add Repo…", systemImage: "plus")
            }
            .buttonStyle(CoreButtonStyle(.plain, size: .small))
            .help("Add another GitHub repo to this project")
        } content: {
            ForEach(repos, id: \.id) { repo in
                RepoRow(project: project, repo: repo, facts: facts?.repos.first { $0.repo == repo.name })
            }
        }
    }
}

private struct RepoRow: View {
    let project: Project
    let repo: Components.Schemas.ProjectRepo
    let facts: RepoFacts?
    @Environment(ProjectsModel.self) private var model

    var body: some View {
        // The mockup's row: the main language's colour, the name and the default branch's last commit. The languages
        // and the commits live on the gallery card.
        row.help(helpText)
    }

    private var dot: Color {
        guard let facts, facts.fetchState != .cantFetch else { return facts == nil ? GlassInk.slate : GlassInk.amber }
        return facts.languages.first.map { LanguageBar.colour($0.name) } ?? GlassInk.slate
    }

    private var helpText: String {
        let languages = facts?.languages.map { "\($0.name) \(Int(($0.share * 100).rounded()))%" } ?? []
        return ([Project.fullName(repo.repoUrl)] + (languages.isEmpty ? [] : [languages.joined(separator: ", ")]))
            .joined(separator: " · ")
    }

    private var row: some View {
        WorkRow(title: repo.name) {
            StatusDot(color: dot)
        } sub: {
            status
        } actions: {
            CoreIconButton(
                symbol: "sparkle", label: "Start an AI Session focused on \(repo.name). It still gets every repo"
            ) {
                model.page.focus = StartFocus(repo: repo.name)
                model.page.focusRequest += 1
            }
            if let url = URL(string: repo.repoUrl.hasSuffix(".git") ? String(repo.repoUrl.dropLast(4)) : repo.repoUrl) {
                CoreIconButton(
                    symbol: "arrow.up.right.square", label: "Open \(Project.fullName(repo.repoUrl)) on GitHub"
                ) {
                    NSWorkspace.shared.open(url)
                }
            }
            // A project keeps at least one repo.
            if project.repoList.count > 1 {
                CoreIconButton(symbol: "trash", label: "Remove this repo from the project…") {
                    model.page.removing = repo
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch facts?.fetchState {
        case nil: Text("\(repo.defaultBranch ?? "default branch") · asking GitHub…")
        case .cantFetch:
            HStack(spacing: Space.s1) {
                Text("Can't fetch").foregroundStyle(GlassInk.amberInk)
                Button("Reconnect GitHub…") { ReconnectGitHub.run(model) }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                    .help(facts?.reason ?? "Sign in to GitHub again so Core can fetch it")
            }
        case .ok:
            let branch = repo.defaultBranch ?? "default branch"
            if facts?.isEmpty == true {
                HStack(spacing: Space.s1) {
                    Text("Empty").foregroundStyle(GlassInk.amberInk)
                    Button("Create the First Commit") {
                        Task { await model.createFirstCommit(in: repo, of: project.id) }
                    }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                    .help(
                        "Add a README as its first commit. AI Sessions and terminals can’t start in a repo with no commits"
                    )
                }
            } else if facts?.pending == true {
                Text("\(branch) · GitHub is still counting commits…")
            } else if let last = facts?.lastCommit {
                Text("\(branch) · \(BranchWords.ago(last.at))")
                    .help(last.message)
            } else {
                Text("\(branch) · no commits yet")
            }
        }
    }
}

/// Core keeps the GitHub login: Reconnect GitHub… signs Core in again from here, with GitHub's device code
/// (`GitHubSignInSheet`).
enum ReconnectGitHub {
    @MainActor static func run(_ model: ProjectsModel) {
        Task { await model.signInToGitHub() }
    }
}

// MARK: First session

/// A project without AI Sessions (the mockup's fresh `nowIsl`): one big field, and a few ideas to start from.
private struct FirstSession: View {
    let project: Project
    @Environment(ProjectsModel.self) private var model

    static let ideas = [
        "Explain how this project is put together", "Find and fix a bug in the main flow",
        "Add tests where they're missing",
    ]

    var body: some View {
        let n = project.repoList.count
        VStack(spacing: Space.s3) {
            IconTile(Route.sessions.symbol, hue: .accent, size: Space.s8 + Space.s3)
            Text("Start the first AI Session").coreFont(size: MacTextSize.title, weight: .semibold)
            Text(
                "Say what should happen in \(project.name). It works across \(n == 1 ? "the repo" : n == 2 ? "both repos" : "all \(n) repos"), and its branches and pull requests show up here."
            )
            .foregroundStyle(GlassInk.secondary).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            // The page's focus, as the header's field would: Repos' sparkle points it at a repo here too.
            let focus = model.page.focus
            HereField(
                project: project, header: true,
                placeholder: focus == .project ? "What should the first AI Session do?" : nil, big: true)
            CoreFlow(spacing: Space.s2, lineSpacing: Space.s2) {
                ForEach(Self.ideas, id: \.self) { idea in
                    Button(idea) { Task { await model.start(idea, focus: focus, in: project) } }
                        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                        .disabled(model.startBlocker(project) != nil)
                        .help("Start an AI Session with this task")
                }
            }
        }
        .frame(maxWidth: FirstLayout.width)
        .padding(Space.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coreIsland()
    }
}

private enum FirstLayout {
    static let width: CGFloat = 560
}
