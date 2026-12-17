import AinkradKit
import AinkradUI
import SwiftUI

/// An AI Session's side panel, Terminal tab: a shell in the session's own worktree on its machine. Pop Out moves it to
/// Terminals (it keeps running); the Focus button pops it out straight into Focus.
struct SessionTerminalTab: View {
    let session: Session
    @Environment(TerminalsModel.self) private var model

    var body: some View {
        let machine = model.machine(session.runnerId)
        let found = model.sessionTerminal(session)
        VStack(alignment: .leading, spacing: Space.s2) {
            if let item = found, model.poppedOut.contains(item.id), item.state.isRunning {
                // Popped out: it runs in Terminals now, and the panel doesn't take it back.
                CoreStateCard(
                    symbol: "arrow.up.forward.square", title: "In Terminals now",
                    line: "This AI Session’s terminal moved to Terminals. It keeps running in the AI Session’s folder.",
                    primary: CoreAction("Show in Terminals") { model.popOut(item.id, focus: false) }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let item = found {
                let repo =
                    item.folder.repo ?? session.repoNames.first
                    ?? model.stores.projects[session.projectId]?.repos?.first?.name
                HStack(spacing: Space.s2) {
                    StateBadge(model.look(item).word, tone: model.look(item).badgeTone)
                    CoreChip(
                        [machine?.name, repo, session.branch].compactMap { $0 }.joined(separator: " · "),
                        symbol: machine?.symbol ?? "server.rack", compact: true
                    )
                    .help(item.folder.label)
                    Spacer(minLength: 0)
                    if item.state.isRunning {
                        Button {
                            model.popOut(item.id, focus: false)
                        } label: {
                            Label("Pop Out", systemImage: "arrow.up.forward.square")
                        }
                        .buttonStyle(CoreButtonStyle(size: .small))
                        .help("Move this terminal to the Terminals app")
                        CoreIconButton(
                            symbol: "arrow.up.left.and.arrow.down.right",
                            label: "Pop out into Focus in Terminals" + TerminalKey.focus.help
                        ) {
                            model.popOut(item.id, focus: true)
                        }
                    }
                }
                .padding(.horizontal, Space.s1)
                TerminalWell(item: item, place: .panel)
                Text(
                    "Opens in this AI Session’s folder on \(machine?.name ?? "its machine"). Pop Out keeps it running in Terminals."
                )
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                .padding(.horizontal, Space.s1)
            } else if machine?.online == false {
                CoreStateCard(
                    symbol: "wifi.slash", title: "\(machine?.name ?? "Its machine") is offline",
                    line: "The terminal opens in this AI Session’s folder once the machine is back."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CoreStateCard(
                    symbol: Route.terminals.symbol, title: "Opening a terminal…",
                    line: "A shell in this AI Session’s folder on \(machine?.name ?? "its machine")."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
        // None yet: one is made, once (again when what it waits on changes: the list loads, the machine comes back).
        .task(id: [session.id, "\(model.loaded)", "\(machine?.online == true)", "\(found == nil)"]) {
            await model.openForPanel(session)
        }
    }
}
