#if os(macOS)
import AppKit
import SwiftUI

/// A command to run somewhere else, in a code well, with Copy. The command wraps; Copy turns into "Copied" for a moment.
/// `onCopy` hears each copy (a sheet that waits for the command to be run).
public struct CoreCommand: View {
    /// How a line too long for the well shows: it wraps (the default), stays on one line that scrolls sideways (an
    /// install line), or ends with "…" (a narrow panel), the whole command in its help and in Copy.
    public enum Layout: Sendable { case wraps, scrolls, truncates }

    let command: String
    let layout: Layout
    let copies: Bool
    let onCopy: () -> Void
    @State private var copied = false

    /// `copies: false` leaves Copy out, for a place that has its own Copy button nearby.
    public init(
        _ command: String, layout: Layout = .wraps, copies: Bool = true, onCopy: @escaping () -> Void = {}
    ) {
        self.command = command
        self.layout = layout
        self.copies = copies
        self.onCopy = onCopy
    }

    private var text: some View {
        Text(command).coreFont(size: MacTextSize.detail, design: .monospaced).textSelection(.enabled)
    }

    public var body: some View {
        HStack(spacing: Space.s2) {
            switch layout {
            case .truncates:
                text.lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading).help(command)
            case .scrolls:
                ScrollView(.horizontal) { text.lineLimit(1).fixedSize() }.scrollIndicators(.never)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .wraps:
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
