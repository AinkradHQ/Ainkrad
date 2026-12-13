import AinkradKit
import AinkradUI
import SwiftUI

/// A line of the map from `from` to `to`: live blue while the machine works, quiet while it idles, faint while it is
/// offline. While it works, `packets` short stretches run along it, drawn from the clock (none under Reduce Motion).
struct MapLine: View {
    enum Look { case live, idle, off, device, oldDevice, cut, ghost, dead, clear }
    let from: CGPoint
    let to: CGPoint
    let look: Look
    var packets = 0
    /// When the line starts drawing itself in, after it appears (the map's stagger).
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// How much of the line is drawn: it draws from its start when it appears; Reduce Motion fades it in instead.
    @Environment(\.mapIntro) private var intro
    @State private var drawn: CGFloat = 0

    var body: some View {
        ZStack {
            LineSegment(from: from, to: to)
                .trim(from: 0, to: reduce ? 1 : drawn)
                .stroke(MapInk.line(look), style: StrokeStyle(lineWidth: Self.width(look), lineCap: .round))
                .opacity(reduce ? drawn : 1)
            if !reduce && drawn == 1 && packets > 0 {
                Packets(from: from, to: to, count: min(packets, 3))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard intro else {
                drawn = 1
                return
            }
            withAnimation(Motion.calm(Motion.out(Motion.reveal), reduce).delay(delay)) { drawn = 1 }
        }
    }

    /// Pulses travelling along the line, drawn from the clock (TimelineView + Canvas), never animated through layout:
    /// a PhaseAnimator moving `.position` here stacked a new animation every frame and froze the app (2026-12-13).
    private struct Packets: View {
        let from: CGPoint
        let to: CGPoint
        let count: Int
        @Environment(\.mapMotion) private var moving

        var body: some View {
            TimelineView(.animation(minimumInterval: MapMotion.frame, paused: !moving)) { time in
                Canvas { context, _ in
                    let now = time.date.timeIntervalSinceReferenceDate
                    let angle = atan2(to.y - from.y, to.x - from.x)
                    for k in 0..<count {
                        let t = (now / MapMotion.packetLap + Double(k) / Double(count)).truncatingRemainder(
                            dividingBy: 1)
                        let point = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
                        var dot = context
                        dot.translateBy(x: point.x, y: point.y)
                        dot.rotate(by: .radians(angle))
                        dot.opacity = 0.9 * min(1, t * 6, (1 - t) * 6)
                        dot.fill(
                            Path(
                                roundedRect: CGRect(
                                    x: -MapSize.packet.width / 2, y: -MapSize.packet.height / 2,
                                    width: MapSize.packet.width, height: MapSize.packet.height),
                                cornerRadius: MapSize.packet.height / 2),
                            with: .color(GlassInk.live))
                    }
                }
            }
        }
    }

    static func width(_ look: Look) -> CGFloat {
        look == .device || look == .oldDevice ? MapSize.deviceLine : MapSize.line
    }

    static func look(_ runner: Runner, busy: Int) -> Look { !runner.online ? .off : busy > 0 ? .live : .idle }
}

/// A straight line whose ends animate: when the map re-flows (the panel opens, an app is revoked), lines glide with
/// their nodes instead of jumping.
struct LineSegment: Shape {
    var from: CGPoint
    var to: CGPoint

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(from.x, from.y), .init(to.x, to.y)) }
        set {
            from = CGPoint(x: newValue.first.first, y: newValue.first.second)
            to = CGPoint(x: newValue.second.first, y: newValue.second.second)
        }
    }

    func path(in rect: CGRect) -> Path {
        Path {
            $0.move(to: from)
            $0.addLine(to: to)
        }
    }
}

/// An app's line off its bus (the mockup's device lines): along the bus, a rounded corner, then down to the app.
struct ElbowLine: Shape {
    let from: CGPoint
    let to: CGPoint

    func path(in rect: CGRect) -> Path {
        let r = min(Space.s2, abs(to.x - from.x), abs(to.y - from.y))
        let dir: CGFloat = to.x >= from.x ? 1 : -1
        return Path {
            $0.move(to: from)
            if abs(to.x - from.x) < 0.5 {
                $0.addLine(to: to)
                return
            }
            $0.addLine(to: CGPoint(x: to.x - dir * r, y: from.y))
            $0.addQuadCurve(to: CGPoint(x: to.x, y: from.y + r), control: CGPoint(x: to.x, y: from.y))
            $0.addLine(to: to)
        }
    }
}

/// A short line from a trunk on the left into a node (a tree's branch): drawn over the node's leading edge, `length`
/// to the left of it.
extension View {
    func mapBranch(_ look: MapLine.Look, length: CGFloat, packets: Int = 0) -> some View {
        overlay(alignment: .leading) {
            GeometryReader { g in
                let y = g.size.height / 2
                MapLine(from: CGPoint(x: -length, y: y), to: CGPoint(x: 0, y: y), look: look, packets: packets)
            }
            .allowsHitTesting(false)
        }
    }
}

/// Branches off one trunk down the left (the mockup's `.trunk`): its content is inset by `inset`, the trunk runs
/// `trunk` from the left edge and stops `tail` above the bottom (it ends at the last branch, not under it).
struct Tree<Content: View>: View {
    let inset: CGFloat
    let trunk: CGFloat
    let tail: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) { content }
            .padding(.leading, inset)
            .background(alignment: .leading) {
                coreShape(1).fill(MapInk.line(.device)).frame(width: MapSize.line)
                    .padding(.leading, trunk).padding(.bottom, tail)
            }
    }
}
