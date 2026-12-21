#if os(macOS)
import AppKit
import SwiftUI

/// A rounded square whose breath runs on Core Animation: the render server plays it, so no SwiftUI update runs per
/// frame and a hidden window costs nothing. Drawn from the clock (a TimelineView) it re-rendered the whole window 15 to
/// 24 times a second while anything was live: 11 % CPU on the desktop, 40 % with Projects open (2026-12-20).
public struct BreathingDot: NSViewRepresentable {
    let color: Color
    let radius: CGFloat
    /// Seconds per breath: full, down to `low` and back; 0 holds it still.
    let period: Double
    var low: Double = 0.3
    /// Seconds behind the shared clock (lights that follow each other).
    var behind: Double = 0

    public init(color: Color, radius: CGFloat, period: Double, low: Double = 0.3, behind: Double = 0) {
        self.color = color
        self.radius = radius
        self.period = period
        self.low = low
        self.behind = behind
    }

    public func makeNSView(context: Context) -> BreathingDotView { BreathingDotView() }

    public func updateNSView(_ view: BreathingDotView, context: Context) {
        // Still under Reduce Motion, and while loops are paused.
        let env = context.environment
        view.set(
            color: NSColor(cgColor: color.resolve(in: env).cgColor), radius: radius,
            period: env.accessibilityReduceMotion || env.coreLoopsPaused ? 0 : period, low: low, behind: behind)
    }
}

public final class BreathingDotView: NSView {
    private(set) var color = NSColor.clear
    private var radius: CGFloat = 0
    private(set) var period: Double = 0
    private var low: Double = 0.3
    private var behind: Double = 0

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    public required init?(coder: NSCoder) { nil }

    func set(color: NSColor?, radius: CGFloat, period: Double, low: Double = 0.3, behind: Double = 0) {
        if let color, color != self.color || radius != self.radius {
            self.color = color
            self.radius = radius
            needsDisplay = true
        }
        guard period != self.period || low != self.low || behind != self.behind else { return }
        self.period = period
        self.low = low
        self.behind = behind
        breathe()
    }

    /// The square is drawn, not a layer colour, so an off-screen picture of the window (`cacheDisplay`) has it too.
    public override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    /// A dot never takes a click from the control it marks.
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        breathe()
    }

    #if DEBUG
    /// Whether the breath is playing (for tests).
    var breathing: Bool { layer?.animation(forKey: Self.key) != nil }
    #endif

    static let key = "breathe"

    private func breathe() {
        guard let layer else { return }
        layer.removeAnimation(forKey: Self.key)
        guard period > 0 else { return }
        let breath = CABasicAnimation(keyPath: "opacity")
        breath.fromValue = 1
        breath.toValue = low
        breath.duration = period / 2
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Every dot breathes in step, from the same clock.
        breath.timeOffset = (CACurrentMediaTime() - behind).truncatingRemainder(dividingBy: period)
        layer.add(breath, forKey: Self.key)
    }
}
#endif
