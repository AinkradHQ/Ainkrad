import SwiftUI

/// A terminal window in a picture: its lines appear one by one, as if typed.
public struct CoreTerminalArt: View {
    public struct Line: Hashable, Sendable {
        public let text: String
        public let tone: Tone?
        public init(_ text: String, tone: Tone? = nil) {
            self.text = text
            self.tone = tone
        }
    }

    /// The window's traffic lights, in the system's colours: the one place circles belong.
    private static let lights = [Color(hex: 0xFF5F57), Color(hex: 0xFEBC2E), Color(hex: 0x28C840)]

    let lines: [Line]
    let width: CGFloat
    @Environment(\.corePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var shown = 0

    public init(_ lines: [Line], width: CGFloat = 260) {
        self.lines = lines
        self.width = width
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: 6) {
                ForEach(Self.lights, id: \.self) { Circle().fill($0).frame(width: 9, height: 9) }
            }
            .padding(.bottom, Space.s1)
            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                Text(line.text).coreFont(size: MacTextSize.meta, design: .monospaced)
                    .foregroundStyle(line.tone.map { palette.tone($0) } ?? GlassInk.primary)
                    .lineLimit(1).truncationMode(.middle)
                    .opacity(i < shown ? 1 : 0)
            }
        }
        .padding(Space.s4)
        .frame(width: width, alignment: .leading)
        .coreArtWell(radius: Radius.cardMac, fill: GlassInk.shade(0.28))
        .task(id: lines) {
            shown = 0
            try? await Task.sleep(for: .milliseconds(reduce ? 0 : 350))
            for i in lines.indices {
                withAnimation(.easeOut(duration: Motion.hover)) { shown = i + 1 }
                try? await Task.sleep(for: .milliseconds(reduce ? 120 : 700))
            }
        }
        .accessibilityElement(children: .combine)
    }
}
