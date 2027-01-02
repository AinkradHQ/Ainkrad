import AinkradKit
import AinkradUI
import SwiftUI

/// At the top of a session whose machine lacks a tool its project needs: what is missing, and the ways on. Nothing
/// while the start is held (no machine yet) or once the session is over.
struct SessionToolsNotice: View {
    let session: Session
    @Environment(SessionsModel.self) private var model

    var body: some View {
        let stores = model.stores
        if session.state != .ended, session.state != .failed, !stores.held(session.id),
            let runner = stores.runners[session.runnerId], let project = stores.projects[session.projectId]
        {
            let needs = project.toolNeeds
            let lacking = MachineTools.lacks(needs, tools: runner.tools)
            if !lacking.isEmpty { notice(runner, project, needs: needs, lacking: lacking) }
        }
    }

    private func notice(_ runner: Runner, _ project: Project, needs: [String], lacking: [String]) -> some View {
        let one = lacking.count == 1
        let place = Self.place(
            RunPlace.all(for: session, in: model.stores), for: session, needs: needs,
            runners: model.stores.runners.records, sessions: model.stores.sessions.records)
        return CoreNotice(
            symbol: "exclamationmark.triangle",
            title: "\(runner.name) has \(NewProjectDraft.list(lacking.map { "no \(MachineTools.name($0))" }))",
            text: "\(project.name) needs \(one ? "it" : "them"). Steps that use \(one ? "it" : "them") fail here.",
            tone: .caution
        ) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s2) { actions(place, lacking: lacking, runner: runner) }
                VStack(alignment: .trailing, spacing: Space.s2) { actions(place, lacking: lacking, runner: runner) }
            }
        }
        .frame(maxWidth: SessionStart.width)
        .padding(.horizontal, Space.s6)
        .padding(.top, Space.s3)
    }

    @ViewBuilder private func actions(_ place: RunPlace?, lacking: [String], runner: Runner) -> some View {
        if let place {
            Button(place.title) { Task { await model.runAgain(session.id, at: place) } }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                .help("Stop it here and start its task again there, in a new AI Session")
        }
        CopyInstallLine(commands: lacking, runner: runner, toast: model.showToast)
    }

    /// The session's agent on another machine known to have everything: one with a free slot first, as the session
    /// would wait on a full one.
    static func place(
        _ places: [RunPlace], for session: Session, needs: [String], runners: [Runner], sessions: [Session]
    ) -> RunPlace? {
        let complete = places.compactMap { place -> (place: RunPlace, runner: Runner)? in
            guard place.agent == session.agent, place.runner != session.runnerId,
                let runner = runners.first(where: { $0.id == place.runner }), MachineTools.hasAll(needs, runner)
            else { return nil }
            return (place, runner)
        }
        let free = complete.first { (MachineFacts.slots($0.runner, sessions: sessions).free ?? 0) > 0 }
        return (free ?? complete.first)?.place
    }
}
