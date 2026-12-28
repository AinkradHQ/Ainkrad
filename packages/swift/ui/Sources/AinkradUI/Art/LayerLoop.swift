import SwiftUI

#if os(macOS)
import AppKit
#endif

/// A loop Core Animation plays on a picture SwiftUI drew once (`CoreLayerLoop`).
public enum CoreLayerMotion: Equatable, Sendable {
    /// By `offset` and back, `seconds` each way, eased (a project picture's drift).
    case drift(CGSize, seconds: Double)
    /// A bell's swing about its top's centre: a second's rest, the swing, three seconds' rest, again.
    case bellSwing
    /// Grows from its size to `scale` about its centre while it fades out, `seconds` a ring, again and again.
    case ripple(scale: CGFloat, seconds: Double)

    /// The swing, as the bell's keyframes had it: degrees clockwise, each step's seconds.
    static let swing: [(degrees: Double, seconds: Double)] = [(14, 0.12), (-12, 0.14), (6, 0.12), (-3, 0.1), (0, 0.12)]
    static let restBefore = 1.0
    static let restAfter = 3.0
}

/// `content` drawn once by SwiftUI in a view of its own and moved by Core Animation while `on`: no SwiftUI update runs
/// per frame (a SwiftUI loop moving it re-rendered the whole window 120 times a second: five drifting project pictures
/// kept Projects at 30 % CPU, the bell 11 % on the desktop). Still under Reduce Motion and while loops are paused
/// (`coreLoopsPaused`). It fills the space it is given and never takes a click.
public struct CoreLayerLoop<Content: View>: View {
    let motion: CoreLayerMotion
    let on: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.coreLoopsPaused) private var paused

    public init(_ motion: CoreLayerMotion, on: Bool = true, @ViewBuilder content: @escaping () -> Content) {
        self.motion = motion
        self.on = on
        self.content = content
    }

    public var body: some View {
        #if os(macOS)
        LayerLoopHost(content: content, motion: on && !reduce && !paused ? motion : nil)
        #else
        content()
        #endif
    }
}

#if os(macOS)
private struct LayerLoopHost<Content: View>: NSViewRepresentable {
    let content: () -> Content
    let motion: CoreLayerMotion?

    func makeNSView(context: Context) -> LayerLoopView {
        LayerLoopView(NSHostingView(rootView: root(context.environment)))
    }

    func updateNSView(_ view: LayerLoopView, context: Context) {
        view.hosted.rootView = root(context.environment)
        view.play(motion)
    }

    /// The look the content reads, passed on: a hosting view starts from the window's, not this one's.
    private func root(_ env: EnvironmentValues) -> AnyView {
        AnyView(
            content()
                .environment(\.corePalette, env.corePalette)
                .environment(\.colorScheme, env.colorScheme)
                .environment(\.layoutDirection, env.layoutDirection)
                .environment(TextSizePrefs.shared)
                .ignoresSafeArea())
    }
}

final class LayerLoopView: NSView {
    let hosted: NSHostingView<AnyView>
    private var motion: CoreLayerMotion?
    private var playedAt: CGSize?
    static let key = "loop"

    init(_ hosted: NSHostingView<AnyView>) {
        self.hosted = hosted
        super.init(frame: .zero)
        wantsLayer = true
        hosted.wantsLayer = true
        hosted.sizingOptions = []
        addSubview(hosted)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        hosted.frame = bounds
        // The swing turns about the top's centre: a new size needs it set again.
        if playedAt != bounds.size { restart() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        restart()
    }

    #if DEBUG
    /// Whether the loop is playing (for tests).
    var playing: Bool { hosted.layer?.animation(forKey: Self.key) != nil }
    #endif

    /// Plays `motion` (nil: still), set again only when it changes so a redraw keeps the rhythm.
    func play(_ motion: CoreLayerMotion?) {
        guard motion != self.motion else { return }
        self.motion = motion
        restart()
    }

    private func restart() {
        guard let layer = hosted.layer else { return }
        layer.removeAnimation(forKey: Self.key)
        playedAt = bounds.size
        guard window != nil, let animation = motion.flatMap({ Self.animation($0, layer: layer, size: bounds.size) })
        else {
            return
        }
        layer.add(animation, forKey: Self.key)
    }

    static func animation(_ motion: CoreLayerMotion, layer: CALayer, size: CGSize) -> CAAnimation? {
        switch motion {
        case .drift(let offset, let seconds):
            guard offset != .zero, seconds > 0 else { return nil }
            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            // A layer's y goes up: SwiftUI's down is negative here.
            move.toValue = NSValue(caTransform3D: CATransform3DMakeTranslation(offset.width, -offset.height, 0))
            move.duration = seconds
            move.autoreverses = true
            move.repeatCount = .infinity
            move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            return move
        case .ripple(let scale, let seconds):
            guard seconds > 0, size.width > 0, size.height > 0 else { return nil }
            // About the centre, from the layer's anchor (AppKit's sit at the corner).
            let x = (0.5 - layer.anchorPoint.x) * size.width
            let y = (0.5 - layer.anchorPoint.y) * size.height
            var grown = CATransform3DMakeTranslation(x, y, 0)
            grown = CATransform3DScale(grown, scale, scale, 1)
            let grow = CABasicAnimation(keyPath: "transform")
            grow.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            grow.toValue = NSValue(caTransform3D: CATransform3DTranslate(grown, -x, -y, 0))
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let ring = CAAnimationGroup()
            ring.animations = [grow, fade]
            ring.duration = seconds
            ring.repeatCount = .infinity
            ring.timingFunction = CAMediaTimingFunction(name: .easeOut)
            return ring
        case .bellSwing:
            guard size.height > 0 else { return nil }
            // The top's centre, from the layer's anchor (AppKit's sit at the corner).
            let x = (0.5 - layer.anchorPoint.x) * size.width
            let y = (1 - layer.anchorPoint.y) * size.height
            func turn(_ degrees: Double) -> NSValue {
                // A layer's y goes up: clockwise is a negative angle.
                var t = CATransform3DMakeTranslation(x, y, 0)
                t = CATransform3DRotate(t, -degrees * .pi / 180, 0, 0, 1)
                return NSValue(caTransform3D: CATransform3DTranslate(t, -x, -y, 0))
            }
            let steps = CoreLayerMotion.swing
            let length = steps.reduce(0) { $0 + $1.seconds }
            var at = 0.0
            var times: [NSNumber] = [0]
            for step in steps {
                at += step.seconds
                times.append(NSNumber(value: at / length))
            }
            let swing = CAKeyframeAnimation(keyPath: "transform")
            swing.values = [turn(0)] + steps.map { turn($0.degrees) }
            swing.keyTimes = times
            swing.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: steps.count)
            swing.beginTime = CoreLayerMotion.restBefore
            swing.duration = length
            let group = CAAnimationGroup()
            group.animations = [swing]
            group.duration = CoreLayerMotion.restBefore + length + CoreLayerMotion.restAfter
            group.repeatCount = .infinity
            return group
        }
    }
}
#endif
