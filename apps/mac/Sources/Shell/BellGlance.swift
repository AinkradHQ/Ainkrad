import AinkradUI
import SwiftUI

/// "Needs you": what waits on the person. A permission request is answered right here, under all of what it would
/// run; anything else (a question, a plan, a blocked or failed session, failed checks) opens its session, and a
/// waiting decision opens Decisions on it. Opens from the bell; Esc or a click outside closes it.
struct BellGlance: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        GlancePanel(title: "Needs you", width: 380 - Space.s4) {
            if let asks = shell.asks, !asks.isEmpty {
                ForEach(asks) { ask in row(ask).transition(.opacity) }
            } else {
                EmptyLine("Nothing needs you. Your AI Sessions keep working.").padding(.horizontal, Space.s2)
            }
        }
        .coreAnimation(Motion.out(Motion.ui), value: shell.asks)
    }

    @ViewBuilder private func row(_ ask: ShellItem) -> some View {
        let open = ask.decision.map(ShellAction.openDecision) ?? .openSession(id: ask.id)
        let label = Button {
            shell.perform(open)
        } label: {
            ItemLabel(item: ask, titleLines: ask.answerable ? nil : 2)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(CoreQuietPressStyle())
        .help("Open it: \(ask.title)")
        Group {
            if let request = ask.request {
                // The buttons sit under the words: beside them, a command was cut to "Wants to run cd harbor…".
                VStack(alignment: .trailing, spacing: Space.s2) {
                    label
                    HStack(spacing: Space.s2) {
                        Button("Deny") { shell.perform(.answer(id: ask.id, ask: request, allow: false)) }
                            .buttonStyle(CoreButtonStyle(.secondary))
                            .help("Deny it this once")
                        Button("Allow once") { shell.perform(.answer(id: ask.id, ask: request, allow: true)) }
                            .buttonStyle(CoreButtonStyle(.prominent))
                            .help("Allow it this once")
                    }
                }
            } else {
                HStack(spacing: Space.s3) {
                    label
                    Button(ask.decision == nil ? "Open" : "Answer…") { shell.perform(open) }
                        .buttonStyle(CoreButtonStyle(.secondary))
                        .help(ask.decision == nil ? "Open its AI Session" : "Answer it in Decisions")
                }
            }
        }
        .padding(.horizontal, Space.s2).padding(.vertical, 6)
        .frame(minHeight: 44)
    }
}
