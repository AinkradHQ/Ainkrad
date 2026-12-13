import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// A timeline tile's popover (the mockup's `popHTML`): the AI Session's title, state and repos, chips for its agent,
/// branch, pull requests, cost and start, then Open AI Session, Open N Pull Requests, and a field that continues from
/// here, focused like the tile's branch and repo.
struct TimelinePopover: View {
    let project: Project
    let sessionID: String
    let close: () -> Void
    @Environment(ProjectsModel.self) private var model
    @Environment(\.corePalette) private var palette

    /// Its height before it is drawn, for opening below or above the tile.
    static let height: CGFloat = 230
    static let width: CGFloat = 340

    var body: some View {
        if let session = model.stores.sessions[sessionID] {
            content(session)
        } else {
            Text("This AI Session is gone.").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .frame(width: Self.width, alignment: .leading)
        }
    }

    private func content(_ session: Session) -> some View {
        let links = TimelinePopover.pullRequestLinks(session)
        return VStack(alignment: .leading, spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(session.title).coreFont(size: MacTextSize.body, weight: .semibold)
                    .foregroundStyle(GlassInk.primary).lineLimit(2)
                HStack(spacing: Space.s1) {
                    StatusDot(color: palette.tone(session.state.tone))
                    Text("\(session.state.label) · \(reposLine(session))")
                }
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
            }
            CoreFlow(spacing: Space.s1, lineSpacing: Space.s1) {
                CoreChip(model.stores.agentName(session), symbol: Route.sessions.symbol)
                if let branch = session.branch { CoreChip(branch, symbol: "arrow.triangle.branch") }
                ForEach(session.pullRequests.indices, id: \.self) { i in
                    let pr = session.pullRequests[i]
                    CoreChip(
                        ["#\(pr.number)", pr.repo].compactMap { $0 }.joined(separator: " "),
                        symbol: "arrow.triangle.pull")
                }
                if let cost = session.usage.costUsd {
                    CoreChip(cost.formatted(.currency(code: "USD")), symbol: "chart.bar")
                }
                CoreChip("started \(BranchWords.ago(session.createdAt))", symbol: "clock.arrow.circlepath")
            }
            HStack(spacing: Space.s2) {
                Button("Open AI Session") {
                    close()
                    model.openSession(session.id)
                }
                .buttonStyle(CoreButtonStyle(.prominent, size: .small))
                if !links.isEmpty {
                    Button(links.count == 1 ? "Open Pull Request" : "Open \(links.count) Pull Requests") {
                        for link in links { NSWorkspace.shared.open(link) }
                    }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .help("Open them on GitHub")
                }
            }
            HereField(
                project: project, focus: TimelinePopover.focus(session), placeholder: "Continue from here…",
                close: close)
        }
        .frame(width: Self.width, alignment: .leading)
    }

    /// "all repos", "tiles + web", or the project's name when it changed none.
    private func reposLine(_ session: Session) -> String {
        let repos = session.repoNames
        let all = project.repoList.count
        if repos.isEmpty { return project.name }
        return repos.count == all && all > 1 ? "all repos" : repos.joined(separator: " + ")
    }

    /// Continue from here: the session's branch in the first repo it changed; the whole project when it made none.
    static func focus(_ session: Session) -> StartFocus {
        guard let branch = session.branch else { return .project }
        return StartFocus(repo: session.repoNames.first ?? session.branches?.first?.repo, branch: branch)
    }

    /// Its pull requests on GitHub.
    static func pullRequestLinks(_ session: Session) -> [URL] {
        (session.branches ?? []).compactMap { $0.prUrl.flatMap(URL.init(string:)) }
    }
}
