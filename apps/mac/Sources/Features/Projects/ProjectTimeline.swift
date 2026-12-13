import AinkradKit
import AinkradUI
import SwiftUI

/// Timeline (the mockup's `timeIsl`): every AI Session's steps and pull requests as one stream, oldest left, newest
/// right, in columns of two tiles under each day's name. Only whole columns show; ‹ › page by a screenful, loading older
/// pages from Core as they are reached. 7 Days or 30 Days. A session working right now ends the stream with a
/// "Working now" tile (C8). A tile opens a popover: Open AI Session, its pull requests, Continue from here… (C9).
struct TimelineIsland: View {
    let project: Project
    @Environment(ProjectsModel.self) private var model
    @State private var width: CGFloat = 0

    var body: some View {
        let state = model.page.timeline
        let now = Date.now
        let live = model.sessions(of: project.id).filter { $0.archived != true && $0.state.isRunning }
        let columns = TimelineColumn.columns(state.events + live.map { liveEvent($0, at: now) })
        let fit = max(1, Int((width + Tiles.gap) / (Tiles.width + Tiles.gap)))
        let shown = TimelineColumn.window(count: columns.count, fit: fit, offset: state.offset)
        let canEarlier = shown.lowerBound > 0 || state.next != nil
        Island(
            "Timeline",
            subtitle: width > Tiles.roomy ? "Every AI Session, branch and pull request, as it happened" : nil,
            fill: true
        ) {
            if !columns.isEmpty {
                CoreIconButton(symbol: "chevron.left", label: "Show earlier events") { earlier(fit, columns.count) }
                    .disabled(!canEarlier)
                CoreIconButton(symbol: "chevron.right", label: "Show later events") {
                    model.page.timeline.offset = max(0, state.offset - fit)
                }
                .disabled(state.offset == 0)
            }
            CoreTabs(
                "Timeline range", tabs: [CoreTab(7, "7 Days"), CoreTab(30, "30 Days")],
                selection: Bindable(model).page.timeline.days)
        } content: {
            // How many columns fit is read from a zero-height clear row, which takes exactly the offered width; measuring
            // the tiles themselves kept one column too many and widened the island past its window.
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 0).frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.width
                    } action: {
                        width = $0
                    }
                if let failed = state.failed {
                    IslandNote(failed)
                } else if !state.loaded {
                    IslandNote("Loading the timeline…")
                } else if columns.isEmpty {
                    IslandNote(
                        model.sessions(of: project.id).isEmpty
                            ? "The timeline fills in as AI Sessions run, with every branch and pull request they make in each repo."
                            : "Nothing happened in this time.")
                } else {
                    HStack(alignment: .top, spacing: Tiles.gap) {
                        ForEach(columns[shown]) { column in
                            VStack(alignment: .leading, spacing: Space.s2) {
                                Text(
                                    column.index == 0 || column.id == columns[shown].first?.id
                                        ? dayName(column.day) : " "
                                )
                                .coreFont(size: MacTextSize.detail, weight: .semibold)
                                .foregroundStyle(GlassInk.secondary)
                                ForEach(column.events.indices, id: \.self) { i in
                                    tile(column.events[i], live: column.events[i].at == now)
                                }
                            }
                            .frame(width: Tiles.width, alignment: .topLeading)
                        }
                    }
                }
            }
            .clipped()
        }
        .onChange(of: state.days) { model.page.timeline.offset = 0 }
    }

    private func dayName(_ day: Date) -> String { TimelineColumn.dayName(day, now: .now) }

    /// A screenful back; past the oldest loaded column, the page before it from Core.
    private func earlier(_ fit: Int, _ count: Int) {
        let offset = model.page.timeline.offset + fit
        if offset + fit > count, model.page.timeline.next != nil {
            Task {
                await model.loadEarlierTimeline(project.id)
                model.page.timeline.offset = min(
                    offset, max(0, TimelineColumn.columns(model.page.timeline.events).count - fit))
            }
        } else {
            model.page.timeline.offset = min(offset, max(0, count - fit))
        }
    }

    private func tile(_ event: TimelineEvent, live: Bool) -> some View {
        TimelineTile(
            event: event, live: live, multi: project.repoList.count > 1, repos: repos(event), line: line(event)
        ) { close in
            TimelinePopover(project: project, sessionID: event.sessionId, close: close).environment(model)
        }
    }

    /// The "Working now" tile of a session working right now: its step once its thread is loaded, else its agent.
    private func liveEvent(_ session: Session, at now: Date) -> TimelineEvent {
        let step = model.stores.histories[session.id]?.steps.last.map(StepText.title)
        return TimelineEvent(
            at: now, kind: .working, sessionId: session.id, sessionTitle: session.title,
            detail: step ?? model.stores.agentName(session))
    }

    /// What happened, in a few words: the prompt, the question, the error, or the pull request's branch.
    private func line(_ event: TimelineEvent) -> String {
        let session = model.stores.sessions[event.sessionId]
        guard event.kind == .prOpened || event.kind == .prMerged else {
            if let detail = event.detail, !detail.isEmpty { return detail.replacingOccurrences(of: "\n", with: " ") }
            // Started, ready, done: who did it, and on which branch.
            return [session.map { model.stores.agentName($0) }, session?.branch].compactMap { $0 }
                .joined(separator: " · ")
        }
        return session?.branches?.first { $0.prUrl == event.detail }?.name ?? event.repo ?? ""
    }

    /// The repos to name on a tile: the pull request's, else those its AI Session changed.
    private func repos(_ event: TimelineEvent) -> [String] {
        if let repo = event.repo { return [repo] }
        return model.stores.sessions[event.sessionId]?.repoNames ?? []
    }
}

/// One event: its kind with an icon and words, the time, the AI Session's title, and a quiet line (the repos and the
/// detail Core gave).
private struct TimelineTile<Popover: View>: View {
    let event: TimelineEvent
    /// The "Working now" tile.
    let live: Bool
    let multi: Bool
    let repos: [String]
    let line: String
    @ViewBuilder let popover: (_ close: @escaping () -> Void) -> Popover
    @State private var hover = false
    @State private var open = false
    @Environment(\.corePalette) private var palette

    var body: some View {
        Button {
            open.toggle()
        } label: {
            VStack(alignment: .leading, spacing: Space.s1) {
                HStack(spacing: Space.s1) {
                    if live {
                        StatusDot(color: palette.tone(.positive))
                        Text("Working now").fontWeight(.semibold).lineLimit(1)
                        Spacer(minLength: Space.s1)
                        Text("now").foregroundStyle(GlassInk.tertiary)
                    } else {
                        Image(systemName: event.symbol).accessibilityHidden(true)
                        Text(event.words).fontWeight(.semibold).lineLimit(1)
                        Spacer(minLength: Space.s1)
                        Text(event.at, format: .dateTime.hour().minute()).monospacedDigit().foregroundStyle(
                            GlassInk.tertiary)
                    }
                }
                .coreFont(size: MacTextSize.meta)
                .foregroundStyle(
                    live
                        ? palette.tone(.positive)
                        : event.tone == .neutral ? GlassInk.secondary : palette.tone(event.tone))
                Text(event.sessionTitle).coreFont(size: MacTextSize.body, weight: .semibold)
                    .foregroundStyle(GlassInk.primary).lineLimit(1)
                HStack(spacing: Space.s1) {
                    // A tile is narrow: its first repo, then "+N" for the rest, never past its edge.
                    if multi, let first = repos.first {
                        RepoChip(name: first, help: repos.joined(separator: ", "))
                        if repos.count > 1 {
                            RepoChip(name: "+\(repos.count - 1)", help: repos.joined(separator: ", "))
                        }
                    }
                    Text(line).lineLimit(1).truncationMode(.tail)
                }
                .clipped()
                .coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.secondary)
            }
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Space.s2)
            .frame(width: Tiles.width, alignment: .leading)
            .background(hover || open ? GlassInk.wellHover : GlassInk.card, in: coreShape(Radius.control))
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .corePopover(isPresented: $open, height: TimelinePopover.height) { popover { open = false } }
        .help("\(event.sessionTitle): jump in")
        .accessibilityLabel("\(live ? "Working now" : event.words), \(event.sessionTitle)")
    }

}

private enum Tiles {
    static let width: CGFloat = 212
    static let gap: CGFloat = Space.s2
    /// Wide enough for the island's line under its title.
    static let roomy: CGFloat = 640
}
