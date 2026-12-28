import SwiftUI

/// Where a wizard stands: one rounded bar per step (done and current fill with the accent), the step names under them, the
/// current one in full ink. `showsCount` adds a quiet "Step 3 of 4" above, for long names or few of them.
public struct CoreStepper: View {
    let steps: [String]
    let at: Int
    let showsCount: Bool
    @Environment(\.corePalette) private var palette

    public init(_ steps: [String], at: Int, showsCount: Bool = false) {
        self.steps = steps
        self.at = min(max(at, 0), max(steps.count - 1, 0))
        self.showsCount = showsCount
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            if showsCount {
                Text("Step \(at + 1) of \(steps.count)", bundle: .module).coreFont(size: MacTextSize.meta)
                    .foregroundStyle(palette.text2)
            }
            HStack(spacing: Space.s2) {
                ForEach(steps.indices, id: \.self) { i in
                    coreShape(2).fill(i <= at ? palette.accent.ink : palette.track).frame(height: Space.s1)
                }
            }
            .coreAnimation(Motion.out(Motion.ui), value: at)
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                ForEach(steps.indices, id: \.self) { i in
                    Text("\(i + 1) \(steps[i])", bundle: .module)
                        .coreFont(size: MacTextSize.meta, weight: i == at ? .semibold : .regular)
                        .foregroundStyle(i == at ? palette.text : palette.text2.opacity(0.7))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(at + 1) of \(steps.count)")
        .accessibilityValue(steps.indices.contains(at) ? steps[at] : "")
    }
}

/// Where something stands on a short way, as steps (e.g. Off → Test keys → Real keys): the steps passed join in the
/// accent, the current one is lit.
public struct StepTrack: View {
    @Environment(\.corePalette) private var palette
    let steps: [String]
    let at: Int
    public init(_ steps: [String], at: Int) {
        self.steps = steps
        self.at = at
    }
    public var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, name in
                if i > 0 {
                    coreShape(1).fill(i <= at ? palette.accent.fill : GlassInk.track).frame(width: 14, height: 2)
                }
                Text(name)
                    .coreFont(size: MacTextSize.meta, weight: i == at ? .semibold : .regular)
                    .foregroundStyle(i == at ? .white : GlassInk.secondary)
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(
                        i == at ? palette.accent.fill.opacity(0.75) : GlassInk.well, in: coreShape(Radius.chip))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(steps.indices.contains(at) ? steps[at] : "Unknown"), step \(at + 1) of \(steps.count)")
    }
}
