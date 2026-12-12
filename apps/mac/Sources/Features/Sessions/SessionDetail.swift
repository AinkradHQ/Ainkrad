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

    var body: some View {
        if let session = model.selected {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    SessionHeader(session: session)
                    SessionThread(session: session)
                        .frame(maxHeight: .infinity)
                    SessionComposer(session: session)
                }
                if let panel = model.panel {
                    SessionPanel(session: session, tab: panel)
                        .frame(width: panelWidth)
                        .overlay(alignment: .leading) { PanelEdge(width: $panelWidth) }
                        .padding([.trailing, .vertical], Space.s3)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .task(id: session.id) { await model.openHistory(session.id) }
        } else {
            SessionStart()
        }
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
                        let review =
                            session.state == .waiting && !(model.stores.histories[session.id]?.edits ?? []).isEmpty
                        Text(review ? "Ready to review" : session.state.label).foregroundStyle(GlassInk.secondary)
                    }
                    Text(line).foregroundStyle(GlassInk.tertiary)
                }
                .coreFont(size: MacTextSize.detail)
                .lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            ChangesButton(session: session)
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
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s4)
        .padding(.bottom, Space.s2)
    }

    /// "Orbit · claude · Opus 5.5 on studio-mac": what the state doesn't say.
    private var line: String {
        let machine = model.machineName(session.runnerId).map { " on \($0)" } ?? ""
        let modelName = model.stores.histories[session.id]?.setting("model")?.current?.name
        let agent = [model.agentName(session), modelName].compactMap { $0 }.joined(separator: " · ")
        return [model.projectName(session.projectId), "\(agent)\(machine)"].compactMap { $0 }.joined(separator: " · ")
    }
}

/// "Changes +148 −40": the edits it made in this conversation; opens the Changes tab.
private struct ChangesButton: View {
    let session: Session
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let diffs = model.stores.histories[session.id]?.edits ?? []
        if !diffs.isEmpty {
            let counts = diffs.map { DiffLine.counts(DiffLine.lines(old: $0.oldText, new: $0.newText)) }
            Button {
                model.open(.changes)
            } label: {
                HStack(spacing: Space.s2) {
                    Text("Changes")
                    CoreDiffCounts(
                        added: counts.map(\.added).reduce(0, +), removed: counts.map(\.removed).reduce(0, +))
                }
            }
            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            .help("Review what it changed")
            if session.takesPrompt || session.state.isOver {
                PullRequestButton(session: session)
            }
        }
    }
}

/// Opens a pull request from the session's branch, once it's ready; then opens that pull request.
private struct PullRequestButton: View {
    let session: Session
    @Environment(SessionsModel.self) private var model

    var body: some View {
        if let url = session.prUrl.flatMap(URL.init(string:)) {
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
        items.append(
            CoreDropdownItem("Copy Branch Name", symbol: "arrow.triangle.branch") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.branch, forType: .string)
            })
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
