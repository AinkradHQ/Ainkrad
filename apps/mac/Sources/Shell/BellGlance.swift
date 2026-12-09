import AinkradUI
import SwiftUI

/// "Needs you": the open questions, answerable right here. Opens from the amber bell; Esc or a click outside closes it.
struct BellGlance: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Needs you").coreFont(size: MacTextSize.headline, weight: .semibold)
                .padding(.horizontal, Space.s2).padding(.top, 6).padding(.bottom, Space.s2)
                .accessibilityAddTraits(.isHeader)
            if let asks = shell.asks, !asks.isEmpty {
                ForEach(asks) { ask in row(ask) }
            } else {
                Text("Nothing needs you.").foregroundStyle(ShellInk.tertiary)
                    .padding(.horizontal, Space.s2).frame(height: 44)
            }
        }
        .frame(width: 380 - Space.s4, alignment: .leading)
        .corePanel(radius: Radius.cardMac, padding: Space.s2)
        .coreEscape {
            shell.glanceOpen = false
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Needs you")
    }

    private func row(_ ask: ShellItem) -> some View {
        HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: 0) {
                Text(ask.title).coreFont(size: MacTextSize.body, weight: .medium)
                Text(ask.detail).coreFont(size: 12).foregroundStyle(ShellInk.tertiary)
            }
            .lineLimit(1)
            .help(ask.title)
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
