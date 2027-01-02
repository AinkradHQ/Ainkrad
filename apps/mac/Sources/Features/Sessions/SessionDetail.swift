import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// The right side of the window: the open session (its header, its conversation, the box to write to it, and the side
/// panel when open), or the start screen when none is open.
struct SessionDetail: View {
    @Environment(SessionsModel.self) private var model
    /// The side panel's width, kept across launches; its left edge drags it.
    @AppStorage("sessions.panelWidth") private var panelWidth = SessionDetail.panelDefault
    /// The AI Sessions window's width: a narrow one (tiled, half screen) gets a narrower panel, or the panel in the
    /// conversation's place, never a layout wider than the window.
    let window: CGFloat

    /// The panel's width until its edge is dragged, and how far the drag takes it.
    static let panelDefault = 360.0
    static let panelRange = 300.0...640.0

    var body: some View {
        if let session = model.selected {
            open(session)
        } else {
            SessionStart()
        }
    }

    private func open(_ session: Session) -> some View {
        let row = SidePanelWidth.row(window: window, panelOpen: model.panel != nil, listHidden: model.sidebarHidden)
        let beside = SidePanelWidth.beside(tile: row, wanted: panelWidth)
        let waiting = model.stores.histories[session.id]?.openAsk.flatMap { ask in ask.readablePlan.map { (ask.id, $0) }
        }
        // No room beside the conversation: the plan that waits is read in its place, over its answers.
        let inPlace = model.panel == .plan && beside == nil ? waiting?.1 : nil
        let full = model.panel != nil && beside == nil && inPlace == nil
        // The composer holds the request, so without it the panel would hide that the session waits.
        let asks =
            full
            && session.pendingAsk.map { !model.answered.contains(SessionsModel.askKey(session.id, $0.askId)) } == true
        return VStack(spacing: 0) {
            SessionHeader(session: session)
            SessionToolsNotice(session: session)
            if asks {
                CoreNotice(symbol: "questionmark.bubble", title: "It asks you something.", tone: .caution) {
                    BackToConversation()
                }
                .padding(.horizontal, Space.s3)
            }
            HStack(spacing: 0) {
                if !full {
                    VStack(spacing: 0) {
                        Group {
                            if let inPlace, let waiting {
                                PlanReader(plan: inPlace, ask: waiting.0)
                            } else {
                                SessionThread(session: session)
                            }
                        }
                        .frame(maxHeight: .infinity)
                        SessionComposer(session: session)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                }
                // One place in the tree at every width, so its terminal stays put when the window is resized.
                if let panel = model.panel, inPlace == nil {
                    panelView(session, panel, width: beside, cap: row / 2, noticeAbove: asks)
                }
            }
        }
        // A plan arrives: where there is room it opens beside the conversation by itself.
        .onChange(of: waiting?.0) { _, plan in
            // Room as it will be with the panel open, where the list has given way.
            let room = SidePanelWidth.row(window: window, panelOpen: true, listHidden: model.sidebarHidden)
            if plan != nil, SidePanelWidth.beside(tile: room, wanted: panelWidth) != nil { model.open(.plan) }
        }
        .task(id: session.id) { await model.openHistory(session.id) }
    }
}

extension SessionDetail {
    /// `width` nil: it takes the conversation's place, with no edge to drag.
    fileprivate func panelView(
        _ session: Session, _ tab: SidePanel, width: CGFloat?, cap: CGFloat, noticeAbove: Bool
    ) -> some View {
        SessionPanel(session: session, tab: tab, full: width == nil, noticeAbove: noticeAbove)
            .frame(width: width)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .overlay(alignment: .leading) {
                if let width { PanelEdge(width: $panelWidth, shown: width, cap: cap) }
            }
            .padding([.trailing, .vertical], Space.s3)
            .padding(.leading, width == nil ? Space.s3 : 0)
            .transition(.move(edge: .trailing).combined(with: .opacity))
    }
}

/// The side panel's left edge: drag it to make the panel wider or narrower, within `SessionDetail.panelRange` and
/// never past half the row (`cap`).
private struct PanelEdge: View {
    @Binding var width: Double
    /// What the panel shows now, where a drag starts from: the kept width may be wider than the row allows.
    let shown: Double
    let cap: Double
    @State private var start: Double?

    var body: some View {
        Color.clear
            .frame(width: Space.s2)
            .contentShape(Rectangle())
            .offset(x: -Space.s1)
            .onHover { inside in inside ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let from = start ?? shown
                        start = from
                        let range = SessionDetail.panelRange
                        let most = max(range.lowerBound, min(range.upperBound, cap))
                        width = min(most, max(range.lowerBound, from - drag.translation.width))
                    }
                    .onEnded { _ in start = nil }
            )
            .accessibilityHidden(true)
    }
}

/// The session's title over one quiet line (its state and how long it has worked, project, agent, model, machine), and
/// on the right: its changes, the side panel, and a menu of what can be done to it.
private struct SessionHeader: View {
    let session: Session
    @Environment(SessionsModel.self) private var model
    @Environment(\.corePalette) private var palette
    /// Its width: below `roomy` the changes button is an icon, so the pull request button keeps its place.
    @State private var width: CGFloat = 0
    private static let roomy: CGFloat = 620
    /// The space between the title and the line under it.
    private static let titleGap: CGFloat = 2

    var body: some View {
        HStack(alignment: .center, spacing: Space.s3) {
            SidebarToggle()
            VStack(alignment: .leading, spacing: Self.titleGap) {
                if model.renaming == session.id {
                    TitleField(session: session)
                } else {
                    Text(session.title).coreFont(size: MacTextSize.title, weight: .semibold)
                        .foregroundStyle(GlassInk.primary)
                        .lineLimit(1)
                        .help("\(session.title). Double-click to rename")
                        .onTapGesture(count: 2) { model.renaming = session.id }
                }
                HStack(spacing: Space.s2) {
                    StatusDot(color: palette.tone(session.phase.tone), size: StatusDot.small)
                    if session.state == .working {
                        WorkingTime().foregroundStyle(GlassInk.secondary)
                    } else {
                        let review = session.phase == .ready && model.changeCounts(session.id) != nil
                        Text(review ? "Ready to review" : session.phaseLabel).foregroundStyle(GlassInk.secondary)
                    }
                    if let checked = session.checked(), let label = session.checksLabel() {
                        Label(label, systemImage: checked.words.symbol)
                            .foregroundStyle(palette.tone(checked.words.tone))
                            .help("What GitHub's checks say about its pull request's last commit")
                    }
                    Text(line).foregroundStyle(GlassInk.tertiary)
                }
                .coreFont(size: MacTextSize.detail)
                .lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            ChangesButton(session: session, compact: width < Self.roomy)
            CoreIconButton(
                symbol: "sidebar.right",
                label: model.panel == nil ? "Show the side panel (⌥⌘P)" : "Hide the side panel (⌥⌘P)",
                selected: model.panel != nil
            ) {
                model.togglePanel()
            }
            // Commands, not a list to search, however many apply.
            CoreDropdown(items: SessionActions.items(session, model), searchable: false) {
                Image(systemName: "ellipsis").coreFont(size: MacTextSize.body, weight: .medium)
                    .foregroundStyle(GlassInk.secondary)
                    .frame(width: MacSize.controlMd, height: MacSize.controlMd)
                    .contentShape(coreShape(Radius.control))
            }
            .help("More for this AI Session")
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        .coreModal(isPresented: naming) { BranchNameSheet(session: session) }
        .coreModal(isPresented: askingPullRequest) {
            if let ask = model.pullRequestAsk {
                if ask.kind == .edit {
                    PullRequestEditSheet(ask: ask)
                } else {
                    PullRequestSheet(session: session, ask: ask)
                }
            }
        }
        // Reads the branch again whenever the session changes state, so a finished turn's files show.
        .task(id: "\(session.id) \(session.state)") {
            guard session.state != .working else { return }
            await model.loadChanges(session.id)
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s4)
        .padding(.bottom, Space.s2)
    }

    private var askingPullRequest: Binding<Bool> {
        Binding {
            model.pullRequestAsk?.session == session.id
        } set: {
            if !$0 { model.pullRequestAsk = nil }
        }
    }

    private var naming: Binding<Bool> {
        Binding {
            model.naming == session.id
        } set: {
            if !$0 {
                model.naming = nil
                model.namingRepo = nil
            }
        }
    }

    /// "Orbit · claude on studio-mac · Opus 5.5": what the state doesn't say. The model comes last: a line too long
    /// for the header loses its end, and the model menu under the thread says the model too.
    private var line: String {
        // Held for the person's answer: its machine is still only Ainkrad's pick.
        let runner = model.stores.held(session.id) ? nil : model.machineName(session.runnerId)
        let machine = runner.map { " on \($0)" } ?? ""
        let running = model.stores.histories[session.id]?.setting("model")?.current
        let words = [
            model.projectName(session.projectId), "\(model.agentName(session))\(machine)",
            running.map { ModelMenu.running(MenuChoice($0)) },
        ]
        return words.compactMap { $0 }.joined(separator: " · ")
    }
}

/// "Changes +148 −40": what is on the session's branch; opens the Changes tab. Then its pull request: at half a
/// screen with the side card open the header had room for one of the two, and the pull request lost (2027-01-01), so
/// in a `compact` header the changes are an icon.
private struct ChangesButton: View {
    let session: Session
    var compact = false
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let counts = model.changeCounts(session.id)
        if let counts, compact {
            CoreIconButton(
                symbol: "plusminus", label: "Review what it changed (+\(counts.added) −\(counts.removed))"
            ) {
                model.open(.changes)
            }
        } else if let counts {
            Button {
                model.open(.changes)
            } label: {
                HStack(spacing: Space.s2) {
                    Text("Changes")
                    CoreDiffCounts(added: counts.added, removed: counts.removed)
                }
            }
            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            .fixedSize()
            .help("Review what it changed")
        }
        // A pull request that is open stays one click away, whatever the diff says now.
        if counts != nil || (session.branches ?? []).contains(where: { $0.prUrl != nil }) {
            PullRequestButton(session: session).fixedSize()
        }
    }
}

/// Opens a pull request from the branch checked out, after its sheet; then opens that pull request. Changes made
/// without a branch go up on a branch named from the title (`suggestedBranch`); ••• Rename Branch… renames it. While the agent works
/// on the files Core takes no push, so the button waits (and says why), and an open pull request can still be viewed.
private struct PullRequestButton: View {
    let session: Session
    @Environment(SessionsModel.self) private var model

    private static let busyHelp = "It's still working on these files. Push when it's done, or stop it first"

    var body: some View {
        let busy = !session.canOpenPullRequest
        if session.spansRepos {
            acrossRepos(busy: busy)
        } else if let url = session.pullRequest(session.branch) {
            if !busy, model.needsPush(session.id) {
                pushNew { await model.openPullRequest(session.id, update: true) }
            } else {
                Button("View Pull Request") { NSWorkspace.shared.open(url) }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .help("Open its pull request on GitHub")
            }
        } else {
            Button(model.pushing == session.id ? "Pushing…" : "Open Pull Request…") {
                model.askPullRequest(session.id)
            }
            .buttonStyle(CoreButtonStyle(.prominent, size: .small, busy: model.pushing == session.id))
            .disabled(model.pushing != nil || busy)
            .help(
                busy ? Self.busyHelp : "Look at its title and description, then push its branch and open it on GitHub")
        }
    }

    /// Across repos: one button for every repo's pull request, opening those not open yet and showing the rest.
    @ViewBuilder private func acrossRepos(busy: Bool) -> some View {
        let heads = session.repoHeads
        let allOpen = heads.allSatisfy { $0.prUrl != nil }
        if allOpen, !busy, model.needsPush(session.id) {
            pushNew { await model.pushNewChanges(session.id) }
        } else if allOpen {
            // One pull request per repo: pick which to open, not every tab at once.
            CoreDropdown(
                items: heads.compactMap { head in
                    guard let repo = head.repo, let url = head.prUrl.flatMap(URL.init(string:)) else { return nil }
                    return CoreDropdownItem(
                        "\(repo) \(url.pullRequestNumber)", id: repo, symbol: "arrow.up.right.square"
                    ) {
                        NSWorkspace.shared.open(url)
                    }
                }
            ) {
                HStack(spacing: Space.s1) {
                    Text("View Pull Requests")
                    Image(systemName: "chevron.down").imageScale(.small)
                }
            }
            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            .help("Open one of its pull requests on GitHub")
        } else {
            Button(model.pushing == session.id ? "Pushing…" : "Open Pull Requests…") {
                model.askPullRequest(session.id, kind: .openAll)
            }
            .buttonStyle(CoreButtonStyle(.prominent, size: .small, busy: model.pushing == session.id))
            .disabled(model.pushing != nil || busy)
            .help(
                busy
                    ? Self.busyHelp
                    : "Look at the title and description, then push each repo's branch and open one in each: \(heads.compactMap(\.repo).joined(separator: ", "))"
            )
        }
    }
}

extension PullRequestButton {
    /// The agent changed files after the last push: its pull request lacks them until they go up.
    func pushNew(_ push: @escaping () async -> Void) -> some View {
        Button(model.pushing == session.id ? "Pushing…" : "Push New Changes") {
            Task { await push() }
        }
        .buttonStyle(CoreButtonStyle(.prominent, size: .small, busy: model.pushing == session.id))
        .disabled(model.pushing != nil)
        .help("Commit and push what it changed since the last push, so its pull request has it")
    }
}

/// Renames the branch the session is on (or names one for changes made without), before its pull request opens.
private struct BranchNameSheet: View {
    let session: Session
    @Environment(SessionsModel.self) private var model
    @State private var name = ""

    var body: some View {
        CoreSheet(model.namingRepo.map { "Rename Branch in \($0)" } ?? "Rename Branch", symbol: "arrow.triangle.branch")
        {
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("Its pull request opens from this branch.")
                // The field takes Return itself, so it renames too.
                CoreTextField("Branch", placeholder: "feat/short-summary", text: $name, mono: true)
                    .onSubmit(rename)
            }
        } footer: {
            CoreDialogFooter(
                cancel: CoreAction("Cancel", key: .cancel) { model.naming = nil },
                primary: CoreAction("Rename", key: .primary, run: rename))
        }
        .onAppear {
            let head = session.repoHeads.first { $0.repo == model.namingRepo }
            name = head?.name ?? session.branch ?? session.suggestedBranch
        }
    }

    private func rename() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let repo = model.namingRepo
        Task { await model.nameBranch(session.id, to: trimmed, repo: repo) }
    }
}

/// The session's name, being edited: Return keeps it, Escape or clicking away leaves it as it was.
private struct TitleField: View {
    let session: Session
    @Environment(SessionsModel.self) private var model
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.plain)
            .coreFont(size: MacTextSize.title, weight: .semibold)
            .foregroundStyle(GlassInk.primary)
            .focused($focused)
            // A field's surface, so it shows that the title can be typed in now.
            .padding(.horizontal, Space.s2)
            .frame(height: MacSize.controlSm)
            .coreFieldSurface(focused: focused)
            .onAppear { text = session.title }
            // A Mac text field selects its words as it takes the cursor.
            .coreTypesOnAppear($focused)
            .onSubmit { Task { await model.rename(session.id, to: text) } }
            .onExitCommand { model.renaming = nil }
            .onChange(of: focused) { _, now in if !now { model.renaming = nil } }
            .accessibilityLabel("AI Session name")
    }
}

/// Hides or shows the list (⌃⌘S), so the conversation can take the whole window.
struct SidebarToggle: View {
    @Environment(SessionsModel.self) private var model
    /// In a narrow window the list lies over the conversation (`listOver`); it said "Hide" while hidden (2026-12-26).
    private var shown: Bool { model.narrow ? model.listOver : !model.sidebarHidden }

    var body: some View {
        CoreIconButton(
            symbol: "sidebar.left", label: shown ? "Hide the list (⌃⌘S)" : "Show the list (⌃⌘S)"
        ) {
            model.toggleSidebar()
        }
    }
}
