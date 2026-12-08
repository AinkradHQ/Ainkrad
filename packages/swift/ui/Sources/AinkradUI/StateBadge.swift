import SwiftUI

/// State badge: a small square in the state's colour and the word. Colour is never the only cue.
public struct StateBadge: View {
    let label: String
    let tone: Tone
    @Environment(\.corePalette) private var palette

    public init(_ label: String, tone: Tone) {
        self.label = label
        self.tone = tone
    }

    public init(_ status: some StatusDisplay) { self.init(status.label, tone: status.tone) }

    public var body: some View {
        // A small square in the state's colour and the word (Ahmed, 2026-11-15: no tinted fill): the square carries the
        // colour, the word carries the meaning.
        HStack(spacing: Space.s1 + 2) {
            coreShape(2).fill(palette.tone(tone)).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(label).coreFont(size: MacTextSize.meta, weight: .medium).foregroundStyle(GlassInk.secondary)
        }
        .frame(minHeight: MacSize.chip)
        .fixedSize()
        .layoutPriority(2)  // titles shrink before badges
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("State: \(label)")
    }
}
