import SwiftUI

/// A time or quantity left as a bar (`fx.meter`): a rounded track and a fill that shrinks. The accent, or amber when it is nearly out;
/// pair it with words, the bar alone never says which. Reduce Motion: the glide stays, it is a tick, not travel.
public struct CoreMeter: View {
    let value: Double
    let low: Bool
    let height: CGFloat
    let label: String
    let tint: Color?
    let track: Color?
    @Environment(\.corePalette) private var palette

    /// The share from which a meter of something filling up (a context, a quota) reads as nearly full.
    public nonisolated static let nearlyFull = 0.8

    /// `value` is 0...1. `tint` and `track` replace the fill's and the track's colours, for a meter that isn't a time
    /// or quantity left (a plan's progress, how full a context is).
    public init(
        _ value: Double, low: Bool = false, height: CGFloat = Space.s1, label: String, tint: Color? = nil,
        track: Color? = nil
    ) {
        self.value = min(max(value, 0), 1)
        self.low = low
        self.height = height
        self.label = label
        self.tint = tint
        self.track = track
    }

    public var body: some View {
        coreShape(height / 2).fill(track ?? palette.track)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    coreShape(height / 2).fill(tint ?? (low ? palette.warning : palette.accent.ink))
                        .frame(width: geo.size.width * value)
                        .animation(.linear(duration: 1), value: value)
                }
            }
            .frame(height: height)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }
}
