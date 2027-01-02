import AinkradKit
import AinkradUI
import SwiftUI

private let askDiffHeight: CGFloat = 180
private let askDiffOpenHeight: CGFloat = 480
/// An edit of more lines than fit in `askDiffHeight` offers "Show All".
private let askDiffLines = 10

/// What would run or be passed on, as written: it scrolls when it is taller than its cap, and Copy takes all of it.
struct AskBlock: View {
    let text: String
    let help: String
    var parts: [SessionTimeline.AskPart] = []

    var body: some View {
        HStack(alignment: .top, spacing: Space.s2) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text(text).coreFont(size: MacTextSize.detail, design: .monospaced)
                        .foregroundStyle(GlassInk.primary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !parts.isEmpty { AskParts(parts: parts) }
                }
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: askDiffHeight)
            .fixedSize(horizontal: false, vertical: true)
            Button("Copy") { CoreClipboard.copy(text) }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                .help(help)
        }
        .padding(Space.s3)
        .coreWell(radius: Radius.control)
    }
}

/// The commands of a bundle, one per line, those that may change something first: one approval ran a new branch
/// hidden between five reads (2027-01-01 walk).
private struct AskParts: View {
    let parts: [SessionTimeline.AskPart]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.s3, verticalSpacing: Space.s1) {
            ForEach(Array((parts.filter { !$0.reads } + parts.filter(\.reads)).enumerated()), id: \.offset) { _, part in
                GridRow {
                    Text(part.reads ? "Only reads" : "May change")
                        .coreFont(size: MacTextSize.meta, weight: part.reads ? .regular : .semibold)
                        .foregroundStyle(part.reads ? GlassInk.tertiary : GlassInk.primary).fixedSize()
                    Text(part.command).coreFont(size: MacTextSize.detail, design: .monospaced)
                        .foregroundStyle(part.reads ? GlassInk.secondary : GlassInk.primary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One edit of a request: its file once, how much changes, then the lines, wrapped so none is cut at the edge. A
/// long one opens to be read whole: half of a 24-line edit sat in a small box inside the thread (2027-01-01 walk).
struct AskDiff: View {
    let diff: SessionTimeline.FileDiff
    @State private var open = false

    var body: some View {
        let lines = DiffLine.lines(old: diff.oldText, new: diff.newText)
        HStack(spacing: Space.s2) {
            Text(diff.path).coreFont(size: MacTextSize.meta, weight: .medium).foregroundStyle(GlassInk.secondary)
                .lineLimit(1).truncationMode(.head).help(diff.path)
            let counts = DiffLine.counts(lines)
            Text("+\(counts.added) −\(counts.removed)")
                .coreFont(size: MacTextSize.meta).monospacedDigit().foregroundStyle(GlassInk.tertiary).fixedSize()
            Spacer(minLength: 0)
            if lines.count > askDiffLines {
                Button(open ? "Show Less" : "Show All") { open.toggle() }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .help(open ? "Back to a few lines" : "Show the whole edit")
            }
        }
        CoreDiffView(lines, maxHeight: open ? askDiffOpenHeight : askDiffHeight, wraps: true)
    }
}
