import SwiftUI

/// Progress with no end in sight: a rounded bar with a segment that slides, 30 frames a second. Reduce Motion: the whole
/// bar beats between 0.4 and 1 opacity over `Motion.tick` instead of sliding. Never a circle. The one busy bar; pass a
/// frame width from outside.
public struct CoreBusyBar: View {
    @Environment(\.corePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var beat = false
    public init() {}

    public var body: some View {
        Group {
            if reduce {
                coreShape(Space.s1 / 2).fill(palette.accent.ink).opacity(beat ? 1 : 0.4)
                    .animation(.easeInOut(duration: Motion.tick).repeatForever(autoreverses: true), value: beat)
                    .onAppear { beat = true }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate / (Motion.tick * 1.5)
                    let phase = t - t.rounded(.down)
                    GeometryReader { geo in
                        let seg = geo.size.width * 0.3
                        ZStack(alignment: .leading) {
                            coreShape(Space.s1 / 2).fill(palette.track)
                            coreShape(Space.s1 / 2).fill(palette.accent.ink).frame(width: seg)
                                .offset(x: (geo.size.width - seg) * phase)  // grid: ok progress motion, not layout
                        }
                        .clipShape(coreShape(Space.s1 / 2))
                    }
                }
            }
        }
        .frame(height: Space.s1)
        .accessibilityHidden(true)
    }
}

/// Thinking and running tools: a short accent bar whose segment slides along its track, never a spinner or bouncing dots.
/// Under Reduce Motion the segment rests in the middle and the bar breathes in opacity. Decorative: put the words ("Thinking") beside it.
public struct CoreWorkingBar: View {
    let width: CGFloat
    @Environment(\.corePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduce

    public init(width: CGFloat = Space.s8 + Space.s6) { self.width = width }

    public var body: some View {
        let seg = width * 0.4
        TimelineView(.animation(paused: reduce)) { ctx in
            // A 1.2 s sweep eased at both ends: calm travel, not a tick. No pointer input anywhere.
            let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
            let p = reduce ? 0.5 : (1 - cos(t * 2 * .pi)) / 2
            coreShape(Space.s1 / 2).fill(palette.track)
                .overlay(alignment: .leading) {
                    coreShape(Space.s1 / 2).fill(palette.accent.fill).frame(width: seg).offset(x: (width - seg) * p)
                }
        }
        .frame(width: width, height: Space.s1)
        .clipShape(coreShape(Space.s1 / 2))
        .coreBreathing(reduce)
        .accessibilityHidden(true)
    }
}

/// A placeholder block for content on its way: a soft well in whatever shape you pass, breathing between 0.5 and 1 opacity
/// (under Reduce Motion it breathes 1 to 0.6 on the slower fade instead). Size it with a frame.
public struct CoreSkeleton<S: Shape>: View {
    let shape: S
    @State private var beat = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    public init(_ shape: S) { self.shape = shape }
    public var body: some View {
        shape.fill(GlassInk.wellHover)
            .opacity(reduce || beat ? 1 : 0.5)
            .coreLoop(.easeInOut(duration: Motion.tick).repeatForever(autoreverses: true), value: beat)
            .onAppear { beat = true }
            .accessibilityHidden(true)
    }
}

extension CoreSkeleton where S == RoundedRectangle {
    public init() { self.init(coreShape(Radius.control)) }
}
