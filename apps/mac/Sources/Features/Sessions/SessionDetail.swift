import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// The right side of the window: the open session (its header, its conversation, the box to write to it, and the side
/// panel when open), or the start screen when none is open.
struct SessionDetail: View {
    @Environment(SessionsModel.self) private var model
    /// The side panel's width, kept across launches; its left edge drags it.
    @AppStorage("sessions.panelWidth") private var panelWidth = 360.0
    /// How wide this side of the window is: a narrow window (tiled, half screen) gets a narrower panel, or the panel
    /// over the conversation, never a layout wider than the window.
    @State private var width: CGFloat = 0

    /// The narrowest the conversation gets beside the panel, and the narrowest panel worth putting beside it.
    static let threadMinimum: CGFloat = 320
    static let panelMinimum: CGFloat = 260

    var body: some View {
        if let session = model.selected {
            let fit = panelFit
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    SessionHeader(session: session)
                    SessionThread(session: session)
                        .frame(maxHeight: .infinity)
                    SessionComposer(session: session)
                }
                .frame(minWidth: 0, maxWidth: .infinity)
                if let panel = model.panel, !fit.over {
                    panelView(session, panel, width: fit.width)
                }
            }
            .overlay(alignment: .trailing) {
                if let panel = model.panel, fit.over {
                    panelView(session, panel, width: fit.width)
                        .shadow(color: .black.opacity(0.25), radius: 24, x: -4)
                }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                width = $0
            }
            .task(id: session.id) { await model.openHistory(session.id) }
        } else {
            SessionStart()
        }
    }
}

extension SessionDetail {
    /// The panel's width, and whether it sits over the conversation because there's no room beside it.
    fileprivate var panelFit: (width: CGFloat, over: Bool) {
        Self.panelFit(available: width, wanted: panelWidth)
    }

    static func panelFit(available: CGFloat, wanted: Double) -> (width: CGFloat, over: Bool) {
        guard available > 0 else { return (wanted, false) }
        let room = available - threadMinimum - Space.s3
        if room >= wanted { return (wanted, false) }
        if room >= panelMinimum { return (room, false) }
        return (min(wanted, max(0, available - Space.s3 * 2)), true)
    }

    fileprivate func panelView(_ session: Session, _ tab: SidePanel, width: CGFloat) -> some View {
        SessionPanel(session: session, tab: tab)
            .frame(width: width)
            .overlay(alignment: .leading) { PanelEdge(width: $panelWidth) }
            .padding([.trailing, .vertical], Space.s3)
            .transition(.move(edge: .trailing).combined(with: .opacity))
    }
}

/// The side panel's left edge: drag it to make the panel wider or narrower (300 to 640 points).
private struct PanelEdge: View {
    @Binding var width: Double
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
                        let from = start ?? width
                        start = from
                        width = min(640, max(300, from - drag.translation.width))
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
    /// Its width: below `roomy` the pull request button leaves the header (it stays in the ••• menu).
    @State private var width: CGFloat = 0
    private static let roomy: CGFloat = 620

    var body: some View {
        HStack(alignment: .center, spacing: Space.s3) {
            SidebarToggle()
            VStack(alignment: .leading, spacing: 2) {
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
                    coreShape(2).fill(palette.tone(session.state.tone)).frame(width: 7, height: 7)
                    if session.state == .working {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text("Working · \(CoreFormat.span(Int(context.date.timeIntervalSince(session.updatedAt))))")
                        }
                        .foregroundStyle(GlassInk.secondary)
                    } else {
                        let review = session.state == .waiting && model.changeCounts(session.id) != nil
                        Text(review ? "Ready to review" : session.state.label).foregroundStyle(GlassInk.secondary)
                    }
                    Text(line).foregroundStyle(GlassInk.tertiary)
                }
                .coreFont(size: MacTextSize.detail)
                .lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            ChangesButton(session: session, withPullRequest: width >= Self.roomy)
            CoreIconButton(
                symbol: "sidebar.right",
                label: model.panel == nil ? "Show the side panel (⌥⌘P)" : "Hide the side panel (⌥⌘P)",
                selected: model.panel != nil
            ) {
                model.togglePanel()
            }
            CoreDropdown(items: SessionActions.items(session, model)) {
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
        .sheet(isPresented: naming) { BranchNameSheet(session: session) }
        // Reads the branch again whenever the session changes state, so a finished turn's files show.
        .task(id: "\(session.id) \(session.state)") {
            guard session.state != .working else { return }
            await model.loadChanges(session.id)
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s4)
        .padding(.bottom, Space.s2)
    }

    private var naming: Binding<Bool> {
        Binding {
            model.naming == session.id
        } set: {
            if !$0 { model.naming = nil }
        }
    }

    /// "Orbit · claude · Opus 5.5 on studio-mac": what the state doesn't say.
    private var line: String {
        let machine = model.machineName(session.runnerId).map { " on \($0)" } ?? ""
        let modelName = model.stores.histories[session.id]?.setting("model")?.current?.name
        let agent = [model.agentName(session), modelName].compactMap { $0 }.joined(separator: " · ")
        return [model.projectName(session.projectId), "\(agent)\(machine)"].compactMap { $0 }.joined(separator: " · ")
    }
}

/// "Changes +148 −40": what is on the session's branch; opens the Changes tab.
private struct ChangesButton: View {
    let session: Session
    var withPullRequest = true
    @Environment(SessionsModel.self) private var model

    var body: some View {
        if let counts = model.changeCounts(session.id) {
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
            if withPullRequest, session.canOpenPullRequest {
                PullRequestButton(session: session).fixedSize()
            }
        }
    }
}

/// Opens a pull request from the branch checked out, once it's ready; then opens that pull request. Changes made
/// without a branch ask for its name first.
private struct PullRequestButton: View {
    let session: Session
    @Environment(SessionsModel.self) private var model

    var body: some View {
        if let url = session.pullRequest(session.branch) {
            Button("View Pull Request") { NSWorkspace.shared.open(url) }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                .help("Open its pull request on GitHub")
        } else {
            Button {
                Task { await model.openPullRequest(session.id) }
            } label: {
                if model.pushing == session.id {
                    HStack(spacing: Space.s2) {
                        ProgressView().controlSize(.mini)
                        Text("Pushing…")
                    }
                } else {
                    Text("Open Pull Request")
                }
            }
            .buttonStyle(CoreButtonStyle(.prominent, size: .small))
            .disabled(model.pushing != nil)
            .help("Commit and push its branch, then open a pull request on GitHub")
        }
    }
}

/// Renames the branch the session is on (or names one for changes made without), before its pull request opens.
private struct BranchNameSheet: View {
    let session: Session
    @Environment(SessionsModel.self) private var model
    @State private var name = ""

    var body: some View {
        CoreSheet("Rename Branch", symbol: "arrow.triangle.branch") {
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
        .onAppear { name = session.branch ?? session.suggestedBranch }
    }

    private func rename() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        Task { await model.nameBranch(session.id, to: trimmed) }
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
            .onAppear {
                text = session.title
                focused = true
            }
            .onSubmit { Task { await model.rename(session.id, to: text) } }
            .onExitCommand { model.renaming = nil }
            .onChange(of: focused) { _, now in if !now { model.renaming = nil } }
            .accessibilityLabel("AI Session name")
    }
}

/// What can be done to a session: the header's ••• menu and its row's right-click menu.
enum SessionActions {
    /// Only what applies now: a menu hides the rest rather than greying it out.
    @MainActor static func items(_ session: Session, _ model: SessionsModel) -> [CoreDropdownItem] {
        var items: [CoreDropdownItem] = []
        if session.state.isRunning {
            items.append(CoreDropdownItem("Stop", symbol: "stop") { Task { await model.stop(session.id) } })
        }
        if session.state != .starting {
            items.append(
                CoreDropdownItem("Review Changes", symbol: "plusminus") {
                    model.selection = session.id
                    model.open(.changes)
                })
        }
        items.append(
            CoreDropdownItem("Rename…", symbol: "pencil") {
                model.selection = session.id
                model.renaming = session.id
            })
        if let branch = session.branch {
            items.append(
                CoreDropdownItem("Copy Branch Name", symbol: "arrow.triangle.branch") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(branch, forType: .string)
                })
        }
        if session.canOpenPullRequest, model.changeCounts(session.id) != nil {
            if let url = session.pullRequest(session.branch) {
                items.append(
                    CoreDropdownItem("View Pull Request", symbol: "arrow.up.right.square") {
                        NSWorkspace.shared.open(url)
                    })
                // A turn after the pull request opened leaves its changes here until they are pushed.
                items.append(
                    CoreDropdownItem("Push New Changes", symbol: "arrow.up.circle", enabled: model.pushing == nil) {
                        Task { await model.openPullRequest(session.id, update: true) }
                    })
            } else {
                items.append(
                    CoreDropdownItem("Open Pull Request", symbol: "arrow.triangle.pull", enabled: model.pushing == nil)
                    {
                        Task { await model.openPullRequest(session.id) }
                    })
            }
        }
        // Its name can change until its pull request opens.
        if session.canOpenPullRequest, session.pullRequest(session.branch) == nil,
            session.branch != nil || model.changeCounts(session.id) != nil
        {
            items.append(
                CoreDropdownItem("Rename Branch…", symbol: "character.cursor.ibeam") {
                    model.selection = session.id
                    model.naming = session.id
                })
        }
        // The other branches it made: each is its own change, with its own pull request.
        if session.canOpenPullRequest {
            for other in (session.branches ?? []) where other.name != session.branch {
                if let url = other.prUrl.flatMap(URL.init(string:)) {
                    items.append(
                        CoreDropdownItem("View Pull Request for \(other.name)", symbol: "arrow.up.right.square") {
                            NSWorkspace.shared.open(url)
                        })
                } else {
                    items.append(
                        CoreDropdownItem(
                            "Open Pull Request for \(other.name)", symbol: "arrow.triangle.pull",
                            enabled: model.pushing == nil
                        ) {
                            Task { await model.openPullRequest(session.id, branch: other.name) }
                        })
                }
            }
        }
        if session.archived == true {
            items.append(
                CoreDropdownItem("Unarchive", symbol: "tray.and.arrow.up") {
                    Task { await model.archive(session.id, false) }
                })
        } else {
            items.append(
                CoreDropdownItem("Archive", symbol: "archivebox") { Task { await model.archive(session.id) } })
        }
        if session.state.isOver {
            items.append(
                CoreDropdownItem("Delete", symbol: "trash", destructive: true) {
                    Task { await model.delete(session.id) }
                })
        } else {
            items.append(
                CoreDropdownItem("End AI Session", symbol: "xmark.square", destructive: true) {
                    Task { await model.end(session.id) }
                })
        }
        return items
    }
}

/// Hides or shows the list (⌃⌘S), so the conversation can take the whole window.
struct SidebarToggle: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        CoreIconButton(
            symbol: "sidebar.left", label: model.sidebarHidden ? "Show the list (⌃⌘S)" : "Hide the list (⌃⌘S)"
        ) {
            withAnimation(Motion.out(Motion.move)) { model.sidebarHidden.toggle() }
        }
    }
}
