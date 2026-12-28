import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// A line of the map from `from` to `to`: live blue while the machine works, quiet while it idles, faint while it is
/// offline. While it works, `packets` short stretches run along it, on Core Animation (none under Reduce Motion).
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

    /// Pulses travelling along the line, on Core Animation (`PacketsView`): drawn from the clock (TimelineView + Canvas)
    /// they re-rendered the whole window 15 times a second; a PhaseAnimator moving `.position` stacked a new animation
    /// every frame and froze the app (2026-12-13).
    private struct Packets: NSViewRepresentable {
        let from: CGPoint
        let to: CGPoint
        let count: Int
        @Environment(\.coreLoopsPaused) private var paused

        func makeNSView(context: Context) -> PacketsView { PacketsView() }

        func updateNSView(_ view: PacketsView, context: Context) {
            view.set(
                PacketsView.Run(from: from, to: to, count: count, moving: !paused),
                color: GlassInk.live.resolve(in: context.environment).cgColor)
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

/// A line's pulses: one rounded layer each, sliding from `from` to `to` once per `MapMotion.packetLap`, spaced evenly,
/// fading in and out at the ends. Core Animation plays them; while the map rests they hold where they are.
final class PacketsView: NSView {
    struct Run: Equatable {
        var from: CGPoint
        var to: CGPoint
        var count: Int
        var moving: Bool
    }

    private var run: Run?
    private var color: CGColor?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    /// AppKit may drop a layer's animations when its view leaves a window: back in one, the pulses start again.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let run, let color else { return }
        self.run = nil
        set(run, color: color)
    }

    required init?(coder: NSCoder) { nil }

    #if DEBUG
    /// The pulses playing (for tests).
    var playing: Int { layer?.sublayers?.filter { $0.animation(forKey: "lap") != nil }.count ?? 0 }
    #endif

    func set(_ run: Run, color: CGColor) {
        guard run != self.run || color != self.color else { return }
        self.run = run
        self.color = color
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        guard let layer else { return }
        let angle = atan2(run.to.y - run.from.y, run.to.x - run.from.x)
        let now = CACurrentMediaTime()
        for k in 0..<run.count {
            let start = (now / MapMotion.packetLap + Double(k) / Double(run.count)).truncatingRemainder(dividingBy: 1)
            let packet = CALayer()
            packet.bounds = CGRect(origin: .zero, size: MapSize.packet)
            packet.cornerRadius = MapSize.packet.height / 2
            packet.backgroundColor = color
            packet.setAffineTransform(CGAffineTransform(rotationAngle: angle))
            packet.position = Self.point(run, at: start)
            packet.opacity = Float(Self.fade(start))
            layer.addSublayer(packet)
            guard run.moving else { continue }
            let slide = CABasicAnimation(keyPath: "position")
            slide.fromValue = NSValue(point: run.from)
            slide.toValue = NSValue(point: run.to)
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 0.9, 0.9, 0]
            fade.keyTimes = [0, NSNumber(value: 1.0 / 6), NSNumber(value: 5.0 / 6), 1]
            let lap = CAAnimationGroup()
            lap.animations = [slide, fade]
            lap.duration = MapMotion.packetLap
            lap.repeatCount = .infinity
            lap.timeOffset = start * MapMotion.packetLap
            packet.add(lap, forKey: "lap")
        }
    }

    static func point(_ run: Run, at t: Double) -> CGPoint {
        CGPoint(x: run.from.x + (run.to.x - run.from.x) * t, y: run.from.y + (run.to.y - run.from.y) * t)
    }

    /// 0.9 along the middle, fading over the first and last sixth.
    static func fade(_ t: Double) -> Double { 0.9 * min(1, t * 6, (1 - t) * 6) }
}
