import SwiftUI

/// A small area chart of a series drawn from samples the app took itself. Fewer than two samples draws nothing: a chart never
/// shows a line the data does not support. It scales to the series' own maximum.
public struct CoreSpark: View {
    let values: [Double]
    let tone: Tone
    @Environment(\.corePalette) private var palette

    public init(_ values: [Double], tone: Tone = .run) {
        self.values = values
        self.tone = tone
    }

    public var body: some View {
        let ink = tone == .run ? palette.primary : palette.tone(tone)
        Canvas { ctx, size in
            guard values.count >= 2 else { return }
            let top = max(values.max() ?? 1, 0.000_001)
            let step = size.width / CGFloat(values.count - 1)
            func point(_ i: Int) -> CGPoint {
                CGPoint(
                    x: CGFloat(i) * step,
                    y: size.height - CGFloat(min(1, max(0, values[i] / top))) * (size.height - 2) - 1)
            }
            var line = Path()
            line.move(to: point(0))
            for i in 1..<values.count { line.addLine(to: point(i)) }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            ctx.fill(area, with: .color(ink.opacity(0.18)))
            ctx.stroke(line, with: .color(ink), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .frame(height: Space.s6 + Space.s2)
        .accessibilityHidden(true)
    }
}
