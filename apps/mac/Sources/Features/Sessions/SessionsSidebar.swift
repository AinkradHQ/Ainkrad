import AinkradKit
import AinkradUI
import SwiftUI

/// The AI Sessions list: New AI Session, the search and the project filter, then the groups. It fills the window's
/// left edge; the conversation takes the rest.
struct SessionsSidebar: View {
    @Environment(SessionsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @FocusState.Binding var searchFocused: Bool
    @Namespace private var glide

    static let width: CGFloat = 300
    /// Where the list's top fade ends and its bottom fade begins, as shares of its height.
    private static let fadeIn = 0.02
    private static let fadeOut = 0.94

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.s3) {
            Button {
                shell.perform(.newSession)
            } label: {
                Label("New AI Session", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(CoreButtonStyle(.prominent, size: .large))
            .environment(\.coreKeycap, ShellShortcut.newSession.keys)
            .help("Start an AI Session (\(ShellShortcut.newSession.keys))")

            HStack(spacing: Space.s2) {
                CoreSearchField("Find", text: $model.query, keys: "⌥⌘F", focus: $searchFocused)
                ProjectFilter()
            }
            .modifier(LinkNotice())

            TimelineView(.everyMinute) { context in
                content(model.list(at: context.date))
            }
        }
        .padding(.horizontal, Space.s3)
        .padding(.top, Space.s3)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        // Its own island beside the conversation's, over the wallpaper (the AI Sessions mockup).
        .coreIsland()
        .padding([.leading, .vertical], Space.s3)
    }

    @ViewBuilder private func content(_ list: SessionList) -> some View {
        if !model.stores.sessions.loaded {
            VStack(alignment: .leading, spacing: Space.s3) {
                ForEach(0..<6, id: \.self) { _ in CoreSkeleton().frame(height: MacSize.controlLg + Space.s2) }
            }
            .padding(.top, Space.s2)
            .accessibilityLabel("Loading AI Sessions")
        } else if list.isEmpty {
            EmptyLine(emptyLine).padding(.horizontal, Space.s3)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.s1) {
                        ForEach(list.groups) { group in
                            SessionGroupView(group: group, glide: glide)
                        }
                    }
                    .padding(.vertical, Space.s2)
                }
                // ↑ ↓ and ⌘1…9 keep the open session in view.
                .onChange(of: model.selection) { _, id in
                    if let id { withAnimation(Motion.out(Motion.ui)) { proxy.scrollTo(id) } }
                }
            }
            .scrollIndicators(.never)
            // The list fades at its edges instead of being cut, so a half row never looks broken.
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0), .init(color: .black, location: Self.fadeIn),
                        .init(color: .black, location: Self.fadeOut), .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private var emptyLine: String {
        if !model.query.isEmpty { return "No AI Session matches “\(model.query)”." }
        if model.projectFilter != nil { return "No AI Sessions in this project yet." }
        return "Your AI Sessions show up here, sorted by project."
    }
}

/// The project filter: "All projects", or one project, from a glass dropdown.
private struct ProjectFilter: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let projects = model.stores.projects.records
        CoreFilterDropdown(
            model.projectFilter.flatMap(model.projectName) ?? "All projects",
            items: [
                CoreDropdownItem("All projects", checked: model.projectFilter == nil) { model.projectFilter = nil }
            ]
                + projects.map { project in
                    CoreDropdownItem(
                        project.name, id: project.id, symbol: "folder", checked: model.projectFilter == project.id
                    ) { model.projectFilter = project.id }
                }
        )
        .help("Show one project's AI Sessions")
    }
}

/// One group: its heading (folds it), then its sessions under Today, This week and Earlier. Earlier stays closed
/// behind "N earlier" until asked for.
private struct SessionGroupView: View {
    let group: SessionList.Group
    let glide: Namespace.ID
    @Environment(SessionsModel.self) private var model
    @Environment(\.corePalette) private var palette

    var body: some View {
        let folded = model.folded.contains(group.id)
        VStack(alignment: .leading, spacing: Space.s1) {
            heading(folded: folded)
            if !folded {
                ForEach(group.buckets) { bucket in
                    if group.kind == .project {
                        bucketTitle(bucket)
                    }
                    if bucket.age != .earlier || model.showsEarlier.contains(group.id) {
                        ForEach(bucket.sessions) { session in
                            SessionRow(
                                session: session, inNeedsYou: group.kind == .needsYou,
                                projectName: model.projectName(session.projectId),
                                selected: model.selection == session.id, lastAction: model.lastAction(session.id),
                                edits: model.changeCounts(session.id), glide: glide
                            ) { model.selection = session.id }
                            .id(session.id)
                            .coreContextMenu { SessionActions.items(session, model) }
                        }
                    }
                }
            }
        }
        .padding(.bottom, Space.s2)
    }

    private func heading(folded: Bool) -> some View {
        Button {
            withAnimation(Motion.out(Motion.ui)) { model.toggleFold(group.id) }
        } label: {
            HStack(spacing: Space.s2) {
                CoreDisclosureChevron(open: !folded, heading: true).foregroundStyle(GlassInk.tertiary)
                Text(group.title).coreFont(size: MacTextSize.detail, weight: .semibold)
                    .foregroundStyle(group.kind == .needsYou ? palette.tone(.caution) : GlassInk.secondary)
                Spacer(minLength: 0)
                if group.kind == .needsYou {
                    CountBadge(group.count, tone: .caution, label: "AI Sessions need you")
                } else if group.working > 0 {
                    Text("\(group.working) working").coreFont(size: MacTextSize.meta, weight: .medium)
                        .foregroundStyle(GlassInk.tertiary)
                } else {
                    CountBadge(group.count, tone: .neutral)
                }
            }
            .padding(.horizontal, Space.s3)
            .frame(height: MacSize.controlMd)
            .contentShape(Rectangle())
        }
        .buttonStyle(CoreQuietPressStyle(hoverFill: true))
        .help(folded ? "Show \(group.title)" : "Hide \(group.title)")
        .accessibilityAddTraits(.isHeader)
    }

    /// "Today", "This week", or for Earlier a button: "3 earlier" until opened.
    @ViewBuilder private func bucketTitle(_ bucket: SessionList.Bucket) -> some View {
        if bucket.age == .earlier {
            let open = model.showsEarlier.contains(group.id)
            Button {
                withAnimation(Motion.out(Motion.ui)) { model.toggleEarlier(group.id) }
            } label: {
                HStack(spacing: Space.s2) {
                    CoreDisclosureChevron(open: open)
                    Text(open ? "Earlier" : "\(bucket.sessions.count) earlier")
                }
                .coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.tertiary)
                .padding(.horizontal, Space.s3)
                .frame(height: MacSize.controlSm)
                .contentShape(Rectangle())
            }
            .buttonStyle(CoreQuietPressStyle())
        } else {
            Text(bucket.age.rawValue).coreFont(size: MacTextSize.meta, weight: .medium)
                .foregroundStyle(GlassInk.tertiary)
                .padding(.horizontal, Space.s3)
                .padding(.top, Space.s1)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

/// Says so, under the view it's on, when the live link to Core is down; the list keeps what it had and fills in again
/// when Core is back. A drop shorter than two seconds shows nothing. A modifier, so the task that times it hangs on a
/// view that is always there (on an empty view it would never run) and the notice takes no room while hidden.
private struct LinkNotice: ViewModifier {
    @Environment(SessionsModel.self) private var model
    @State private var shown = false

    /// How long the link may be down before the notice shows.
    private static let grace = Duration.seconds(2)

    func body(content: Content) -> some View {
        let down = model.stores.reachable == false
        VStack(alignment: .leading, spacing: Space.s3) {
            content
            if shown {
                CoreNotice(
                    symbol: "bolt.horizontal", title: "Can't reach the Core",
                    text: "Reconnecting… The list catches up when it's back.", tone: .caution
                )
                .transition(.opacity)
            }
        }
        .task(id: down) {
            guard down else {
                withAnimation(Motion.out(Motion.ui)) { shown = false }
                return
            }
            try? await Task.sleep(for: Self.grace)
            if !Task.isCancelled { withAnimation(Motion.out(Motion.ui)) { shown = true } }
        }
    }
}
