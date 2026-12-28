import AinkradUI
import SwiftUI

/// "Needs you": the open questions, answerable right here. Opens from the bell; Esc or a click outside closes it.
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

    private func row(_ ask: ShellItem) -> some View {
        HStack(spacing: Space.s3) {
            Button {
                shell.perform(.openSession(id: ask.id))
            } label: {
                ItemLabel(item: ask).contentShape(Rectangle())
            }
            .buttonStyle(CoreQuietPressStyle())
            .help("Open it: \(ask.title)")
            Spacer(minLength: Space.s2)
            Button("Reject") { shell.perform(.answer(id: ask.id, allow: false)) }
                .buttonStyle(CoreButtonStyle(.secondary))
            Button("Allow once") { shell.perform(.answer(id: ask.id, allow: true)) }
                .buttonStyle(CoreButtonStyle(.prominent))
        }
        .padding(.horizontal, Space.s2).padding(.vertical, 6)
        .frame(minHeight: 44)
    }
}
