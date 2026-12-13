#if os(macOS)
import AppKit
import SwiftUI

/// A command to run somewhere else, in a code well, with Copy. The command wraps; Copy turns into "Copied" for a moment.
/// `onCopy` hears each copy (a sheet that waits for the command to be run).
public struct CoreCommand: View {
    let command: String
    let onCopy: () -> Void
    let oneLine: Bool
    @State private var copied = false

    /// `oneLine` keeps the command on a single line that scrolls sideways instead of wrapping (an install line).
    public init(_ command: String, oneLine: Bool = false, onCopy: @escaping () -> Void = {}) {
        self.command = command
        self.oneLine = oneLine
        self.onCopy = onCopy
    }

    private var text: some View {
        Text(command).coreFont(size: MacTextSize.detail, design: .monospaced).textSelection(.enabled)
    }

    public var body: some View {
        HStack(spacing: Space.s2) {
            if oneLine {
                ScrollView(.horizontal) { text.lineLimit(1).fixedSize() }.scrollIndicators(.never)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                text.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                CoreClipboard.copy(command)
                copied = true
                onCopy()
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
