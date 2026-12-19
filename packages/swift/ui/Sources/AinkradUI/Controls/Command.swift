#if os(macOS)
import AppKit
import SwiftUI

/// A command to run somewhere else, in a code well, with Copy. The command wraps; Copy turns into "Copied" for a moment.
/// `onCopy` hears each copy (a sheet that waits for the command to be run).
public struct CoreCommand: View {
    let command: String
    let onCopy: () -> Void
    let oneLine: Bool
    let truncates: Bool
    let copies: Bool
    @State private var copied = false

    /// `oneLine` keeps the command on a single line that scrolls sideways instead of wrapping (an install line);
    /// `truncates` ends a line too long for its well with "…" instead (a narrow panel), the whole command in its help
    /// and in Copy. `copies: false` leaves Copy out, for a place that has its own Copy button nearby.
    public init(
        _ command: String, oneLine: Bool = false, truncates: Bool = false, copies: Bool = true,
        onCopy: @escaping () -> Void = {}
    ) {
        self.command = command
        self.oneLine = oneLine
        self.truncates = truncates
        self.copies = copies
        self.onCopy = onCopy
    }

    private var text: some View {
        Text(command).coreFont(size: MacTextSize.detail, design: .monospaced).textSelection(.enabled)
    }

    public var body: some View {
        HStack(spacing: Space.s2) {
            if truncates {
                text.lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading).help(command)
            } else if oneLine {
                ScrollView(.horizontal) { text.lineLimit(1).fixedSize() }.scrollIndicators(.never)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                text.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            if copies { copy }
        }
        .padding(.leading, Space.s3).padding(.trailing, copies ? Space.s2 : Space.s3).padding(.vertical, Space.s2)
        .background(GlassInk.shade(0.28), in: coreShape(Radius.control))
    }

    private var copy: some View {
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
}
#endif
