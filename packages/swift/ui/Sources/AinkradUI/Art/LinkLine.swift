import SwiftUI

/// A link between two things in a picture: dashes until `on`, then a live line drawn from the start, with a slow glint.
/// While `busy` (connecting), live pulses run along the dashes toward the far end. Reduce Motion: the line fades in, the
/// dashes breathe instead of the pulses, no glint. Horizontal, or `vertical` (top to bottom).
public struct CoreLinkLine: View {
    let on: Bool
    let busy: Bool
    let vertical: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var drawn: CGFloat = 0

    public init(on: Bool, busy: Bool = false, vertical: Bool = false) {
        self.on = on
        self.busy = busy
        self.vertical = vertical
    }

    public var body: some View {
        ZStack {
            Segment(vertical: vertical)
                .stroke(GlassInk.tertiary.opacity(0.6), style: StrokeStyle(lineWidth: 2, dash: [4, 5]))
                .coreBreathing(busy && !on && reduce)
            if busy && !on && !reduce { Pulse(vertical: vertical) }
            Segment(vertical: vertical).trim(from: 0, to: drawn)
                .stroke(GlassInk.live, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .opacity(reduce ? drawn : 1)
            if on && drawn == 1 && !reduce { Glint(vertical: vertical) }
        }
        .frame(width: vertical ? 3 : nil, height: vertical ? nil : 3)
        .onAppear { drawn = on ? 1 : 0 }
        .onChange(of: on) { _, on in
            withAnimation(reduce ? .easeOut(duration: Motion.hover) : .easeOut(duration: 0.9)) { drawn = on ? 1 : 0 }
        }
        .accessibilityHidden(true)
    }
}

private struct Segment: Shape {
    let vertical: Bool
    func path(in rect: CGRect) -> Path {
        Path {
            $0.move(to: vertical ? CGPoint(x: rect.midX, y: 0) : CGPoint(x: 0, y: rect.midY))
            $0.addLine(to: vertical ? CGPoint(x: rect.midX, y: rect.maxY) : CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// Connecting: a short live stretch that runs from the start to the far end, again and again.
private struct Pulse: View {
    let vertical: Bool

    var body: some View {
        LoopPhase(on: true, animation: .easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { end in
            GeometryReader { g in
                let length = (vertical ? g.size.height : g.size.width) * 0.3
                let at = end ? 0.7 : 0
                LinearGradient(
                    colors: [GlassInk.live.opacity(0), GlassInk.live, GlassInk.live.opacity(0)],
                    startPoint: vertical ? .top : .leading, endPoint: vertical ? .bottom : .trailing
                )
                .frame(width: vertical ? g.size.width : length, height: vertical ? length : g.size.height)
                .clipShape(coreShape(1.5))
                .offset(x: vertical ? 0 : at * g.size.width, y: vertical ? at * g.size.height : 0)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A short bright stretch that runs along a linked line every few seconds.
private struct Glint: View {
    let vertical: Bool

    var body: some View {
        LoopPhase(on: true, animation: .easeInOut(duration: 2.4).repeatForever(autoreverses: false)) { end in
            GeometryReader { g in
                let at = end ? 1.1 : -0.2
                LinearGradient(
                    colors: [.clear, .white.opacity(0.85), .clear], startPoint: vertical ? .top : .leading,
                    endPoint: vertical ? .bottom : .trailing
                )
                .frame(width: vertical ? g.size.width : 18, height: vertical ? 18 : g.size.height)
                .offset(x: vertical ? 0 : at * g.size.width, y: vertical ? at * g.size.height : 0)
            }
            .clipped()
        }
        .allowsHitTesting(false)
    }
}
