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

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.s3) {
            Button {
                shell.perform(.newSession)
            } label: {
                Label("New AI Session", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(CoreButtonStyle(.secondary, size: .large))
            .overlay(alignment: .trailing) {
                CoreKeycap(ShellShortcut.newSession.keys).padding(.trailing, Space.s3).allowsHitTesting(false)
            }
            .help("Start an AI Session (\(ShellShortcut.newSession.keys))")

            HStack(spacing: Space.s2) {
                CoreSearchField("Find", text: $model.query, keys: "⌥⌘F", focus: $searchFocused)
                ProjectFilter()
            }
            LinkNotice()

            TimelineView(.everyMinute) { context in
                content(model.list(at: context.date))
            }
        }
        .padding(.horizontal, Space.s3)
        .padding(.top, Space.s3)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        // Its own card beside the conversation, inset from the window's edges.
        .coreWell()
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
                        .init(color: .clear, location: 0), .init(color: .black, location: 0.02),
                        .init(color: .black, location: 0.94), .init(color: .clear, location: 1),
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
        CoreDropdown(
            items: [
                CoreDropdownItem("All projects", checked: model.projectFilter == nil) { model.projectFilter = nil }
            ]
                + projects.map { project in
                    CoreDropdownItem(
                        project.name, id: project.id, symbol: "folder", checked: model.projectFilter == project.id
                    ) { model.projectFilter = project.id }
                }
        ) {
            HStack(spacing: Space.s1 + 2) {
                Text(model.projectFilter.flatMap(model.projectName) ?? "All projects").lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").coreFont(size: MacTextSize.meta)
                    .foregroundStyle(GlassInk.tertiary)
            }
            .coreFont(size: MacTextSize.body, weight: .medium)
            .foregroundStyle(GlassInk.primary)
            .padding(.horizontal, Space.s3)
            .frame(height: MacSize.controlMd)
            .coreFieldSurface()
            .fixedSize()
        }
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
                Image(systemName: "chevron.down").coreFont(size: MacTextSize.meta, weight: .semibold)
                    .foregroundStyle(GlassInk.tertiary)
                    .rotationEffect(.degrees(folded ? -90 : 0))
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
                    Image(systemName: "chevron.right").coreFont(size: MacTextSize.meta, weight: .semibold)
                        .rotationEffect(.degrees(open ? 90 : 0))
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

/// Says so when the live link to Core is down; the list keeps what it had and fills in again when Core is back. A
/// drop shorter than two seconds shows nothing.
private struct LinkNotice: View {
    @Environment(SessionsModel.self) private var model
    @State private var shown = false

    var body: some View {
        let down = model.stores.reachable == false
        Group {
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
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withAnimation(Motion.out(Motion.ui)) { shown = true } }
        }
    }
}
