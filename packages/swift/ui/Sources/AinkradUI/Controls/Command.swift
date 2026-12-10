#if os(macOS)
import AppKit
import SwiftUI

/// A command to run somewhere else, in a code well, with Copy. The command wraps; Copy turns into "Copied" for a moment.
public struct CoreCommand: View {
    let command: String
    @State private var copied = false

    public init(_ command: String) { self.command = command }

    public var body: some View {
        HStack(spacing: Space.s2) {
            Text(command).coreFont(size: MacTextSize.detail, design: .monospaced).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied ? GlassInk.green : GlassInk.primary)
            }
            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            .accessibilityLabel(copied ? "Copied" : "Copy \(command)")
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        }
        .padding(.leading, Space.s3).padding(.trailing, Space.s2).padding(.vertical, Space.s2)
        .background(GlassInk.shade(0.28), in: coreShape(Radius.control))
    }
}
#endif
