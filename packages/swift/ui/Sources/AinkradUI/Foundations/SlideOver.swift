import SwiftUI

extension AnyTransition {
    /// A slide-over panel coming in from `edge` (an inspector, a quick view): it slides `Space.s4` and fades, on
    /// transform and opacity only, so nothing is laid out again on the way and it can be turned around mid-way. Reduce
    /// Motion: a fade.
    public static func coreSlideOver(from edge: Edge, reduce: Bool) -> AnyTransition {
        .modifier(
            active: SlideOver(progress: 0, edge: edge, distance: coreMove(reduce, Space.s4)),
            identity: SlideOver(progress: 1, edge: edge, distance: coreMove(reduce, Space.s4)))
    }
}

/// How far a slide-over is in, 0 (out) to 1 (in), drawn as an offset and an opacity.
struct SlideOver: ViewModifier, Animatable {
    var progress: Double
    let edge: Edge
    let distance: CGFloat
    @Environment(\.coreMotionProbe) private var probe

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        probe?.report("slideOver", progress)
        let away = (1 - progress) * distance
        return content.opacity(progress)
            .offset(  // grid: ok motion only
                x: edge == .trailing ? away : edge == .leading ? -away : 0,
                y: edge == .bottom ? away : edge == .top ? -away : 0)
    }
}

/// Hears each frame of a shared motion (its name and how far it is, 0 to 1), for a test that checks a motion runs once,
/// one way, without a jump. Never set in the app.
public struct CoreMotionProbe: Equatable, Sendable {
    let id = UUID()
    public let report: @MainActor @Sendable (String, Double) -> Void

    public init(_ report: @escaping @MainActor @Sendable (String, Double) -> Void) { self.report = report }

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

extension EnvironmentValues {
    @Entry public var coreMotionProbe: CoreMotionProbe? = nil
}
