import AinkradKit
import AinkradUI
import SwiftUI

/// One project in the gallery (the mockup's `card()`): its identity art with the live lines over a soft scrim, its name
/// and when it last worked, its repos and machine, what it is written in and how busy it is, then the strip that adds
/// only what the live lines don't say. The whole card opens the project.
struct ProjectCard: View {
    let project: Project
    let index: Int
    @Environment(ProjectsModel.self) private var model
    @State private var shown = false

    var body: some View {
        let facts = model.facts[project.id]
        let pulse = ProjectPulse(sessions: model.sessions(of: project.id), facts: facts, now: .now)
        let runner = model.runner(of: project)
        Button {
            model.open = project.id
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                art(pulse, runner: runner)
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    nameRow(pulse)
                    repoRow(runner)
                    if let facts {
                        HStack(alignment: .bottom, spacing: Space.s4) {
                            LanguageBar(facts.languages)
                            Sparkline(weekly: facts.weekly, caption: Self.commits(facts.commitsThisMonth))
                        }
                        .padding(.top, Space.s3)
                    }
                    Spacer(minLength: 0)
                    if !pulse.parts.isEmpty { RemainderStrip(parts: pulse.parts).padding(.top, Space.s3) }
                }
                .padding(.horizontal, Space.s2)
                .padding(.top, Space.s3)
                .padding(.bottom, Space.s1)
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .padding(Space.s2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .coreIsland()
            .contentShape(coreShape(Radius.pane))
        }
        .buttonStyle(CardPressStyle())
        .help("Open \(project.name)")
        .coreRise(shown, index)
        .onAppear { shown = true }
        .task(id: project.id) { await model.loadFacts(project.id) }
        .accessibilityLabel(pulse.spoken.isEmpty ? project.name : "\(project.name), \(pulse.spoken)")
    }

    private func art(_ pulse: ProjectPulse, runner: Runner?) -> some View {
        ProjectArt(id: project.id, slot: model.slot(of: project.id))
            .frame(height: GalleryLayout.art)
            .clipShape(coreShape(Radius.cardMac))
            .overlay(alignment: .topLeading) {
                if let runner, !runner.online {
                    HStack(spacing: Space.s2) {
                        StatusDot(color: GlassInk.tertiary)
                        Text("\(runner.name) is offline").coreFont(size: MacTextSize.detail, weight: .medium)
                    }
                    .padding(.horizontal, Space.s2)
                    .frame(height: Space.s6)
                    .coreGlass(radius: Radius.chip)
                    .padding(Space.s2)
                }
            }
            .overlay(alignment: .bottom) {
                LiveLines(pulse: pulse).padding(Space.s2)
            }
    }

    private func nameRow(_ pulse: ProjectPulse) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Text(project.name).coreFont(size: MacTextSize.title, weight: .semibold).foregroundStyle(GlassInk.primary)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: Space.s2)
            Text(pulse.lastActive.map { SessionRow.ago($0, now: .now) } ?? "New")
                .coreFont(size: MacTextSize.meta).monospacedDigit().foregroundStyle(GlassInk.tertiary)
        }
    }

    /// The repos as chips, as many as the column's width takes, then "+N" for the rest (named on hover).
    private func repoRow(_ runner: Runner?) -> some View {
        let repos = project.repoList
        return ViewThatFits(in: .horizontal) {
            ForEach((0...repos.count).reversed(), id: \.self) { shown in
                HStack(spacing: Space.s1) {
                    Text(repos.count == 1 ? "1 repo" : "\(repos.count) repos")
                    ForEach(repos.prefix(shown), id: \.id) { repo in
                        SmallChip(name: repo.name, help: Project.fullName(repo.repoUrl))
                    }
                    if shown < repos.count {
                        SmallChip(more: repos.dropFirst(shown).map { Project.fullName($0.repoUrl) })
                    }
                    if let runner { Text("· \(runner.name)").lineLimit(1) }
                }
            }
        }
        .coreFont(size: MacTextSize.detail)
        .foregroundStyle(GlassInk.tertiary)
        .lineLimit(1)
        .padding(.top, Space.s1 / 2)
    }

    static func commits(_ count: Int) -> String { count == 1 ? "1 commit this month" : "\(count) commits this month" }
}

/// The live lines over the art (the mockup's `.live`): needs you in amber, working in green, stopped in red; the title,
/// then when. A quiet project says when it last worked; a new one invites its first AI Session.
private struct LiveLines: View {
    let pulse: ProjectPulse
    @Environment(\.corePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1 / 2) {
            switch pulse.quiet {
            case .new:
                line { Text("No AI Sessions yet · start the first one").foregroundStyle(GlassInk.tertiary) }
            case .lastWork(let at, let title):
                line {
                    Text(Self.lastWork(at)).foregroundStyle(GlassInk.tertiary).fixedSize()
                    Text(title).foregroundStyle(GlassInk.secondary).lineLimit(1)
                }
            case nil:
                ForEach(pulse.lines, id: \.sessionID) { live in
                    line {
                        Text(live.kind.word).fontWeight(.semibold).foregroundStyle(ink(live.kind)).fixedSize()
                        Text(live.title).foregroundStyle(GlassInk.secondary).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Space.s2)
                        Text(SessionRow.ago(live.at, now: .now))
                            .coreFont(size: MacTextSize.meta).monospacedDigit().foregroundStyle(GlassInk.tertiary)
                            .fixedSize()
                    }
                }
            }
        }
        .coreFont(size: MacTextSize.detail)
        .padding(.horizontal, Space.s3 - 2)
        .padding(.vertical, Space.s2 - 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreGlass(radius: Radius.control)
    }

    private func line<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: Space.s2 - 2) { content() }.frame(height: Space.s5)
    }

    private func ink(_ kind: ProjectPulse.Line.Kind) -> Color {
        switch kind {
        case .needsYou, .interrupted: palette.tone(.caution)
        case .working: palette.tone(.positive)
        case .stopped: palette.tone(.critical)
        case .ready, .done: GlassInk.primary
        }
    }

    /// "Last work 6 days ago", "Last work yesterday".
    static func lastWork(_ at: Date) -> String {
        let ago = SessionRow.ago(at, now: .now)
        if ago == "Yesterday" { return "Last work yesterday" }
        return ago.first?.isNumber == true ? "Last work \(ago) ago" : "Last work \(ago)"
    }
}

/// The strip under a card: counts the live lines don't show, and the repos that can't be fetched.
private struct RemainderStrip: View {
    let parts: [ProjectPulse.Part]
    @Environment(\.corePalette) private var palette

    var body: some View {
        CoreFlow(spacing: Space.s3, lineSpacing: Space.s1) {
            ForEach(parts.indices, id: \.self) { i in
                part(parts[i])
            }
        }
        .coreFont(size: MacTextSize.detail)
        .monospacedDigit()
        .foregroundStyle(GlassInk.secondary)
        .padding(.horizontal, Space.s3 - 2)
        .padding(.vertical, Space.s2)
        .frame(maxWidth: .infinity, minHeight: Space.s8 + Space.s1, alignment: .leading)
        .background(GlassInk.well, in: coreShape(Radius.control))
    }

    @ViewBuilder private func part(_ part: ProjectPulse.Part) -> some View {
        HStack(spacing: Space.s2 - 2) {
            switch part {
            case .needsYou: StatusDot(color: GlassInk.amber)
            case .working: StatusDot(color: GlassInk.green)
            case .stopped: StatusDot(color: GlassInk.red)
            case .ready: StatusDot(color: GlassInk.primary)
            case .doneThisWeek: StatusDot(color: GlassInk.tertiary)
            case .openPullRequests:
                Image(systemName: "arrow.triangle.pull").foregroundStyle(GlassInk.tertiary).accessibilityHidden(true)
            case .cantFetch:
                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
            }
            Text(part.text).fontWeight(isNeed(part) ? .medium : .regular)
        }
        .foregroundStyle(isWarning(part) ? palette.tone(.caution) : GlassInk.secondary)
        .fixedSize()
    }

    private func isNeed(_ part: ProjectPulse.Part) -> Bool {
        if case .needsYou = part { return true }
        return false
    }

    private func isWarning(_ part: ProjectPulse.Part) -> Bool {
        switch part {
        case .needsYou, .cantFetch: true
        default: false
        }
    }
}

/// A small chip (the mockup's `.rc`): a repo's short name with its full name on hover, "+N" for repos a row leaves out,
/// or a branch's "Stale".
struct SmallChip: View {
    let name: String
    let help: String

    var body: some View {
        Text(name).coreFont(size: MacTextSize.meta, weight: .medium).foregroundStyle(GlassInk.secondary)
            .padding(.horizontal, Space.s2 - 2)
            .frame(height: Space.s4 + 2)
            .background(GlassInk.well, in: coreShape(Radius.chip - 1))
            .fixedSize()
            .help(help)
    }
}

extension SmallChip {
    /// "+N" for the repos a narrow row leaves out, named on hover.
    init(more hidden: [String]) { self.init(name: "+\(hidden.count)", help: hidden.joined(separator: ", ")) }
}

/// The gallery's last card: New Project….
struct NewProjectCard: View {
    let index: Int
    let action: () -> Void
    @State private var shown = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: Space.s3) {
                IconTile("plus", hue: .slate, size: Space.s8 + Space.s3)
                Text("New Project…").coreFont(size: MacTextSize.title, weight: .semibold).foregroundStyle(
                    GlassInk.primary)
                Text("Pick one or more repos from GitHub").coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: GalleryLayout.newCardHeight)
            .coreIsland()
            .contentShape(coreShape(Radius.pane))
        }
        .buttonStyle(CardPressStyle())
        .help("Make a project from one or more GitHub repos (\(ShellShortcut.newProject.keys))")
        .coreRise(shown, index)
        .onAppear { shown = true }
    }
}

/// A card answers the pointer: it lifts 2 pt on hover and gives a little on press; Reduce Motion keeps it still.
private struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { CardBody(configuration: configuration) }

    struct CardBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var reduce

        var body: some View {
            configuration.label
                .offset(y: coreMove(reduce, hover ? -2 : 0))
                .scaleEffect(configuration.isPressed && !reduce ? 0.99 : 1)
                .onHover { hover = $0 }
                .animation(Motion.out(Motion.ui), value: hover)
                .animation(Motion.out(Motion.press), value: configuration.isPressed)
        }
    }
}
