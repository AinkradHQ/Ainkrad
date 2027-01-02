import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// A group's heading in an island: "Needs you 1" in amber, or "Working 2".
struct GroupLabel: View {
    let title: String
    let count: Int?
    let caution: Bool

    init(_ title: String, count: Int?, caution: Bool) {
        self.title = title
        self.count = count
        self.caution = caution
    }

    var body: some View {
        HStack(spacing: Space.s2) {
            Text(title).coreFont(size: MacTextSize.detail, weight: .semibold)
                .foregroundStyle(caution ? GlassInk.amberInk : GlassInk.secondary)
            if let count { CountBadge(count, tone: caution ? .caution : .neutral) }
        }
        .padding(.top, Space.s3)
        .padding(.bottom, Space.s1)
        .padding(.horizontal, Space.s2)
    }
}

/// A row of an island: something on the left, a title over a quiet line, columns of facts, and its actions on the right,
/// which show on hover (they stay reachable by VoiceOver and the keyboard).
struct WorkRow<Lead: View, Sub: View, Trailing: View, Actions: View>: View {
    let title: String
    let lead: Lead
    let sub: Sub
    let trailing: Trailing
    let actions: Actions
    /// The actions are the row's point (Answer…, Review): they stay visible.
    var showsActions = false
    @State private var hover = false

    init(
        title: String, showsActions: Bool = false, @ViewBuilder lead: () -> Lead, @ViewBuilder sub: () -> Sub,
        @ViewBuilder trailing: () -> Trailing, @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.showsActions = showsActions
        self.lead = lead()
        self.sub = sub()
        self.trailing = trailing()
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .center, spacing: Space.s3) {
            lead
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(title).coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                    .lineLimit(1).truncationMode(.tail)
                sub.coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
            HStack(spacing: Space.s1) { actions }.opacity(hover || showsActions ? 1 : Rows.restingActions)
        }
        .padding(.horizontal, Space.s2)
        .padding(.vertical, Space.s2 - 2)
        .background(hover ? GlassInk.dim : .clear, in: coreShape(Radius.control))
        .contentShape(coreShape(Radius.control))
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
    }
}

/// A row's fault and its fix on one line. Where both don't fit, the fix alone and then the word alone, whole: a
/// narrow Repos card read "Can't fet… Recon…" (2027-01-02 walk).
struct FaultLine<Fix: View>: View {
    let word: String
    let fix: Fix

    init(_ word: String, @ViewBuilder fix: () -> Fix) {
        self.word = word
        self.fix = fix()
    }

    var body: some View {
        let said = Text(word).foregroundStyle(GlassInk.amberInk)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s1) {
                said
                fix
            }
            fix
            said
        }
    }
}

extension WorkRow where Trailing == EmptyView {
    init(
        title: String, showsActions: Bool = false, @ViewBuilder lead: () -> Lead, @ViewBuilder sub: () -> Sub,
        @ViewBuilder actions: () -> Actions
    ) {
        self.init(
            title: title, showsActions: showsActions, lead: lead, sub: sub, trailing: { EmptyView() }, actions: actions)
    }
}

/// A pull request or branch row that can start an AI Session focused on it: the sparkle opens a field under the row
/// (one at a time), the arrow opens it on GitHub; right-click offers the same, in the glass menu.
struct HereRow<Lead: View, Sub: View, Trailing: View>: View {
    let project: Project
    let focus: StartFocus
    let title: String
    let lead: Lead
    let sub: Sub
    let trailing: Trailing
    let link: URL?
    /// Delete this branch (trash on hover, and in the right-click menu); nil when it can't be deleted.
    var delete: (() -> Void)?
    /// How the row's actions are laid out among its neighbours.
    var actions = HereActions.own
    @Environment(ProjectsModel.self) private var model

    init(
        project: Project, focus: StartFocus, title: String, actions: HereActions = .own,
        @ViewBuilder lead: () -> Lead, @ViewBuilder sub: () -> Sub, @ViewBuilder trailing: () -> Trailing,
        link: () -> URL?, delete: () -> (() -> Void)? = { nil }
    ) {
        self.actions = actions
        self.delete = delete()
        self.project = project
        self.focus = focus
        self.title = title
        self.lead = lead()
        self.sub = sub()
        self.trailing = trailing()
        self.link = link()
    }

    var body: some View {
        let open = model.page.inline == focus
        VStack(alignment: .leading, spacing: Space.s1) {
            WorkRow(title: title) {
                lead
            } sub: {
                sub
            } trailing: {
                trailing
            } actions: {
                if actions != .menuOnly {
                    CoreIconButton(symbol: "sparkle", label: "Start an AI Session \(what). It still gets every repo") {
                        toggle()
                    }
                    if let link {
                        CoreIconButton(symbol: "arrow.up.right.square", label: "Open it on GitHub") {
                            NSWorkspace.shared.open(link)
                        }
                    }
                    let trash = CoreIconButton(
                        symbol: "trash", label: "Delete this branch in \(focus.repo ?? "its repo") (Undo with ⌘Z)",
                        action: delete ?? {})
                    if delete != nil { trash } else if actions == .aligned { trash.hidden() }
                }
            }
            .coreContextMenu { menu }
            if open {
                HereField(project: project, focus: focus) { model.page.inline = nil }
                    .padding(.leading, Space.s8 + Space.s3)
                    .padding(.bottom, Space.s2)
                    .transition(.opacity)
            }
        }
        .animation(Motion.out(Motion.ui), value: open)
    }

    private var what: String { focus.pr != nil ? "on this pull request" : "on this branch" }

    private func toggle() { model.page.inline = model.page.inline == focus ? nil : focus }

    private var menu: [CoreDropdownItem] {
        var items = [CoreDropdownItem("Start an AI Session Here…", symbol: "sparkle") { toggle() }]
        if let link {
            items.append(
                CoreDropdownItem("Open on GitHub", symbol: "arrow.up.right.square") { NSWorkspace.shared.open(link) })
        }
        if let delete {
            items.append(CoreDropdownItem("Delete Branch", symbol: "trash", destructive: true) { delete() })
        }
        return items
    }
}

extension HereRow where Trailing == EmptyView {
    init(
        project: Project, focus: StartFocus, title: String, @ViewBuilder lead: () -> Lead, @ViewBuilder sub: () -> Sub,
        link: () -> URL?
    ) {
        self.init(
            project: project, focus: focus, title: title, lead: lead, sub: sub, trailing: { EmptyView() }, link: link)
    }
}

/// How a `HereRow` lays out its hover actions.
enum HereActions {
    /// Only the row's own: a list where no row, or every row, can be deleted.
    case own
    /// A row that can't be deleted keeps the trash's place, so columns line up with the rows that can.
    case aligned
    /// None on the row: they are in its right-click menu. Hidden at rest they still took a third of a narrow row.
    case menuOnly
}

enum Rows {
    /// Row actions at rest: hidden until hover.
    static let restingActions: Double = 0
}

// MARK: Pulse

/// Pulse (the mockup's `pulseIsl`): how many things want a look and the week in AI Sessions, one line per repo, then each
/// thing with its one action. Computed here from the sessions and the facts; never a gauge.
struct PulseIsland: View {
    let project: Project
    let fill: Bool
    @Environment(ProjectsModel.self) private var model
    @Environment(\.corePalette) private var palette
    /// Settings → Projects → Stale branches, observed so a change shows at once.
    @AppStorage(Prefs.staleDays) private var staleDays: Int
    @AppStorage(Prefs.offerCleanup) private var offerCleanup: Bool
    /// Settings → AI Sessions → Show tokens and cost.
    @AppStorage(Prefs.showUsage) private var showUsage: Bool

    var body: some View {
        var health = ProjectHealth(
            project: project, sessions: model.sessions(of: project.id), facts: model.repoFacts[project.id], now: .now,
            staleAfter: Prefs.clampedStale(staleDays), offerCleanup: offerCleanup, onPlan: model.stores.onPlan)
        // An item acted on shows as its done row instead, until Undo brings it back.
        let done = model.page.done
        health.items.removeAll { item in done.contains { $0.id == item.id } }
        return CoreIsland("Pulse", fill: fill) {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: Space.s2) {
                heart(health)
                ForEach(health.items) { item(health, $0) }
                ForEach(done) { PulseDoneRow(done: $0) }
            }
        }
    }

    private func heart(_ health: ProjectHealth) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(alignment: .bottom, spacing: Space.s3) {
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(health.headline).coreFont(size: MacTextSize.title, weight: .semibold)
                        .foregroundStyle(GlassInk.primary)
                    Group {
                        if health.calm {
                            Text("Nothing is waiting on you.")
                        } else {
                            Text(
                                "This week: \(health.weekSessions == 1 ? "1 AI Session" : "\(health.weekSessions) AI Sessions")\(showUsage && health.weekCost > 0 ? " · " + health.weekCost.formatted(.currency(code: "USD")) : "")"
                            )
                        }
                    }
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.s2)
                // Bars only with at least two days to compare: one bar over six dots read as "……|" (2026-12-25 walk).
                if health.perDay.count(where: { $0 > 0 }) > 1 { DayBars(days: health.perDay) }
            }
            ForEach(health.repos, id: \.repo) { line in
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    SmallChip(name: line.repo, help: line.repo)
                    Text(line.text).foregroundStyle(line.ok ? GlassInk.secondary : GlassInk.amberInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .coreFont(size: MacTextSize.detail)
            }
        }
        .padding(Space.s3)
        .background(GlassInk.card, in: coreShape(Radius.cardMac))
    }

    private func item(_ health: ProjectHealth, _ item: ProjectHealth.Item) -> some View {
        PulseCard(symbol: symbol(item), hue: hue(item), fill: GlassInk.card) {
            text(item).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
            action(item)
            if case .waiting(let id, _, _) = item, let session = model.stores.sessions[id],
                model.page.answering == AnswerToggle.key(session, "pulse")
            {
                AnswerChoices(session: session, numbered: false)
            }
        }
    }

    private func symbol(_ item: ProjectHealth.Item) -> String {
        switch item {
        case .cantFetch, .failed: "exclamationmark.triangle"
        case .checks(_, _, _, _, let words): words.symbol
        case .waiting: "questionmark.bubble"
        case .review: "arrow.triangle.pull"
        case .stale: "arrow.triangle.branch"
        }
    }

    private func hue(_ item: ProjectHealth.Item) -> Hue {
        switch item {
        case .cantFetch, .failed: .red
        case .checks(_, _, _, _, let words): words.tone == .critical ? .red : .amber
        case .waiting: .amber
        case .review, .stale: .faint
        }
    }

    private func text(_ item: ProjectHealth.Item) -> Text {
        let bold = { (s: String) in Text(s).fontWeight(.semibold).foregroundStyle(GlassInk.primary) }
        switch item {
        case .cantFetch(let repo, let reason):
            return Text("Core can't fetch ") + bold(repo) + Text(". \(reason)")
        case .waiting(_, let title, let since):
            return bold(title) + Text(" has waited \(BranchWords.span(since)) for your answer.")
        case .review(let repo, let number, let title, _, let since):
            return bold("#\(number) \(title)") + Text(" in \(repo) has waited \(BranchWords.span(since)) for review.")
        case .stale(let branches):
            // What matters before deleting is whether the work is safe (2027-01-01 walk: the card only gave ages).
            let repos = Set(branches.map(\.repo)).sorted().joined(separator: " and ")
            let items = BranchItem.all(model.repoFacts[project.id], project: project, stale: branches)
                .filter { $0.stale != nil }
            return bold(branches.count == 1 ? "1 branch" : "\(branches.count) branches")
                + Text(" in \(repos) had no commits in over \(Prefs.clampedStale(staleDays)) days. ")
                + Text(BranchItem.loss(items, numbered: true))
        case .failed(_, let title, let at):
            return bold(title) + Text(" stopped with an error \(BranchWords.ago(at)).")
        case .checks(_, let title, let number, _, let words):
            return bold("#\(number)") + Text(" from ") + bold(title) + Text(": \(words.sentence).")
        }
    }

    @ViewBuilder private func action(_ item: ProjectHealth.Item) -> some View {
        let small = CoreButtonStyle(.secondary, size: .small)
        switch item {
        case .cantFetch:
            Button("Reconnect GitHub…") { ReconnectGitHub.run(model) }.buttonStyle(small)
        case .waiting(let id, _, _):
            if let session = model.stores.sessions[id], session.askOnTheBell != nil {
                AnswerToggle(session, "pulse")
            } else {
                Button("Answer…") { model.openSession(id) }.buttonStyle(small).help("Open it to answer its question")
            }
        case .review(let repo, let number, _, let branch, _):
            Button("Start a Review Session") {
                Task {
                    await model.startReview(repo: repo, number: number, branch: branch, item: item.id, in: project)
                }
            }
            .buttonStyle(small).disabled(model.startBlocker(project) != nil || model.starting)
            .help("Start an AI Session that reviews this pull request")
        case .stale(let branches):
            // It opens the list with nothing ticked: what goes is picked there, each branch's state in view.
            Button(branches.count == 1 ? "Review 1 Branch…" : "Review \(branches.count) Branches…") {
                model.page.branchKind = .stale
                model.page.section = .branches
            }
            .buttonStyle(small)
            .help("Show the stale branches in Branches & Pull Requests")
        case .failed(let id, _, _):
            HStack(spacing: Space.s2) {
                Button("Try Again") { Task { await model.tryAgain(id, item: item.id) } }.buttonStyle(small)
                    .disabled(model.startBlocker(project) != nil || model.starting)
                    .help("Start it again with its last message")
                Button("Open AI Session") { model.openSession(id) }.buttonStyle(CoreButtonStyle(.plain, size: .small))
                    .help("See what went wrong")
            }
        case .checks(let id, _, _, let url, _):
            HStack(spacing: Space.s2) {
                Button("Open AI Session") { model.openSession(id) }.buttonStyle(small)
                    .help("Ask it to look at its pull request's checks")
                if let url = url.flatMap(URL.init(string:)) {
                    Button("View Pull Request") { NSWorkspace.shared.open(url) }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                        .help("Open its pull request on GitHub")
                }
            }
        }
    }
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

/// One of Pulse's cards (the mockup's `.pi`): an icon tile, then its words and actions under each other. Items and the
/// done rows that replace them share it, so a done row sits exactly where its item was.
struct PulseCard<Content: View>: View {
    let symbol: String
    let hue: Hue
    let fill: Color
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: Space.s3) {
            IconTile(symbol, hue: hue, size: MacSize.controlMd)
            VStack(alignment: .leading, spacing: Space.s2) { content }
            Spacer(minLength: 0)
        }
        .padding(Space.s3)
        .background(fill, in: coreShape(Radius.cardMac))
    }
}

/// AI Sessions started on each of the last seven days, as small rounded bars, today in full ink.
private struct DayBars: View {
    let days: [Int]

    var body: some View {
        let top = max(days.max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: Space.s1 / 2) {
            ForEach(days.indices, id: \.self) { i in
                coreShape(Space.s1 / 2)
                    .fill(i == days.count - 1 ? GlassInk.primary : GlassInk.tertiary)
                    .frame(
                        width: Space.s1 + 1, height: Space.s1 + (Space.s8 - Space.s1) * CGFloat(days[i]) / CGFloat(top))
            }
        }
        .frame(height: Space.s8, alignment: .bottom)
        .help("AI Sessions started each day, last 7 days")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("AI Sessions per day this week: \(days.map(String.init).joined(separator: ", "))")
    }
}
