import SwiftUI

extension Motion {
    /// Shared modal entrance (opacity + 0.97 scale on the UI ease) and its 150 ms exit.
    public static func modal(_ shown: Bool, _ reduce: Bool) -> Animation {
        calm(shown ? out(ui) : exit(0.15), reduce)
    }
    /// Reduce Motion keeps a fade: the 180 ms hover ease replaces `animation`, so a change is never an instant cut.
    public static func calm(_ animation: Animation, _ reduce: Bool) -> Animation {
        reduce ? out(hover) : animation
    }
}

extension Motion {
    /// How long things stay: a passing hint or note, a revealed edge after the pointer leaves (a toast: `ToastItem`).
    public static let note: Double = 2.6
    public static let linger: Double = 1.5
}

extension View {
    /// Motion for a change of layout (a sidebar folding, padding, rows moving): under Reduce Motion nothing animates,
    /// the new layout shows at once.
    public func coreLayoutAnimation<V: Equatable>(_ animation: Animation, value: V) -> some View {
        modifier(LayoutAnimationModifier(animation: animation, value: value))
    }
}

private struct LayoutAnimationModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let animation: Animation
    let value: V
    func body(content: Content) -> some View {
        content.animation(reduce ? nil : animation, value: value)
    }
}

extension View {
    /// Motion with the Reduce Motion fallback: the animation becomes a 180 ms fade, never nil (motion spec). Movement the
    /// caller draws is dropped with `coreMove`.
    public func coreAnimation<V: Equatable>(_ animation: Animation, value: V) -> some View {
        modifier(CoreAnimationModifier(animation: animation, value: value))
    }
}

private struct CoreAnimationModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let animation: Animation
    let value: V
    func body(content: Content) -> some View {
        content.animation(Motion.calm(animation, reduce), value: value)
    }
}

/// Reduce Motion: translate and scale are dropped (opacity stays). One place so every component agrees.
public func coreMove(_ reduce: Bool, _ distance: CGFloat) -> CGFloat { reduce ? 0 : distance }

extension View {
    /// Rises 10 pt and fades in, one after another by `index`; Reduce Motion fades only.
    public func coreRise(_ shown: Bool, _ index: Int) -> some View {
        modifier(RiseModifier(shown: shown, index: index))
    }
}

private struct RiseModifier: ViewModifier {
    let shown: Bool
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content.opacity(shown ? 1 : 0).offset(y: shown || reduce ? 0 : 10)
            .animation(
                Motion.calm(Motion.out(Motion.move), reduce).delay(Double(min(index, 10)) * Motion.stagger),
                value: shown)
    }
}

extension View {
    /// A symbol bounce on pointer enter only (never on leave); none under Reduce Motion.
    public func coreEnterBounce(_ hovering: Bool) -> some View { modifier(EnterBounce(hovering: hovering)) }
}

private struct EnterBounce: ViewModifier {
    let hovering: Bool
    @State private var count = 0
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content.symbolEffect(.bounce, value: count)
            .onChange(of: hovering) { _, now in if now && !reduce { count += 1 } }
    }
}

extension View {
    /// A symbol bounce when `value` changes; none under Reduce Motion (the symbol's new state is the signal).
    public func coreBounce<V: Equatable>(_ value: V) -> some View { modifier(ValueBounce(value: value)) }
}

private struct ValueBounce<V: Equatable>: ViewModifier {
    let value: V
    @State private var count = 0
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content.symbolEffect(.bounce, value: count)
            .onChange(of: value) { if !reduce { count += 1 } }
    }
}

// Motion that loops, gated here so a call site never forgets Reduce Motion or a window nobody sees. Loops SwiftUI draws
// run on `PhaseAnimator` (`LoopPhase`) or a paused-when-unseen `TimelineView`, never a hand-made `repeatForever` (one
// never ends, and kept its view on screen after removal); pictures that only move play on Core Animation
// (`CoreLayerLoop`, `BreathingDot`). Under Reduce Motion only opacity breathes, and only to say work is happening.
extension View {
    /// Opacity breathing between 1 and 0.6 while `on`, `Motion.tick * 2` each way, ease in and out: the one loop Reduce
    /// Motion keeps (opacity only), so busy and progress still show. Still while loops are paused (`coreLoopsPaused`:
    /// the window hidden or covered, the part off screen).
    public func coreBreathing(_ on: Bool = true) -> some View { modifier(Breathing(on: on)) }
    /// A repeating symbol pulse while `active`; under Reduce Motion it breathes in opacity instead.
    public func corePulse(_ active: Bool = true) -> some View {
        modifier(LoopingSymbol(active: active))
    }
}

private struct LoopingSymbol: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content.symbolEffect(.pulse, options: .repeating, isActive: active && !reduce)
            .coreBreathing(active && reduce)
    }
}

struct Breathing: ViewModifier {
    let on: Bool
    @Environment(\.coreLoopsPaused) private var paused
    @Environment(\.accessibilityReduceMotion) private var reduce

    /// Whether it breathes: while on and seen, Reduce Motion or not (it is opacity only, and says work is happening).
    static func runs(on: Bool, paused: Bool, reduce: Bool) -> Bool { on && !paused }

    func body(content: Content) -> some View {
        // Drawn from the clock at a gentle rate: an endless animation redrew the whole window at 120 Hz while anything
        // worked (2026-12-13). Each frame still re-renders the window, so it runs only where it can be seen
        // (2026-12-21). Opacity only, so it runs under Reduce Motion too: it says work is happening.
        let running = Self.runs(on: on, paused: paused, reduce: reduce)
        TimelineView(.animation(minimumInterval: Motion.loopFrame, paused: !running)) { time in
            content.opacity(running ? Self.opacity(at: time.date) : 1)
        }
    }

    /// 1 down to 0.6 and back, `Motion.tick * 2` each way.
    static func opacity(at date: Date) -> Double {
        let period = Motion.tick * 4
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        return 0.8 + 0.2 * cos(phase * 2 * .pi)
    }
}

extension View {
    /// The modal entrance: opacity and a 0.97 scale on the UI ease, 150 ms out; Reduce Motion fades only.
    public func coreModalEntrance() -> some View { modifier(ModalEntrance()) }
}

private struct ModalEntrance: ViewModifier {
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content.scaleEffect(shown || reduce ? 1 : 0.97).opacity(shown ? 1 : 0)
            .animation(Motion.modal(shown, reduce), value: shown)
            .onAppear { shown = true }
    }
}

extension View {
    /// A short side-to-side nudge each time `trigger` changes: "no" (a wrong password, a finger not recognised). Reduce
    /// Motion: none (the message beside it says it).
    public func coreShake(_ trigger: Int) -> some View { modifier(Shake(trigger: trigger)) }
}

private struct Shake: ViewModifier {
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        let still = reduce
        return content.keyframeAnimator(initialValue: CGFloat(0), trigger: trigger) { view, x in
            view.offset(x: still ? 0 : x)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(-7, duration: 0.07)
                CubicKeyframe(6, duration: 0.09)
                CubicKeyframe(-3, duration: 0.08)
                CubicKeyframe(0, duration: 0.1)
            }
        }
    }
}

extension View {
    /// A row that just changed: a soft wash behind it while `lit`, fading out over `Motion.flash` once it isn't (a
    /// Settings row after an edit). Reduce Motion keeps the fade.
    public func coreFlash(while lit: Bool, tint: Color = GlassInk.greenWash, radius: CGFloat = Radius.control)
        -> some View
    {
        background {
            FlashWash(lit: lit, tint: tint, radius: radius)
        }
    }

    /// One soft wash of the live hue over the view each time `trigger` changes to a new value (a terminal's bell),
    /// fading out over `Motion.flash`; never a loop. The same wash as `coreFlash(while:)`, laid over the view.
    public func coreFlash<T: Equatable>(_ trigger: T?, radius: CGFloat = Radius.control) -> some View {
        modifier(FlashOnce(trigger: trigger, radius: radius))
    }
}

/// The one flash drawing: a tint in the view's shape that appears at once and fades out when it goes.
private struct FlashWash: View {
    let lit: Bool
    let tint: Color
    let radius: CGFloat

    var body: some View {
        coreShape(radius).fill(lit ? tint : .clear)
            .animation(lit ? nil : .easeOut(duration: Motion.flash), value: lit)
            .allowsHitTesting(false)
    }
}

private struct FlashOnce<T: Equatable>: ViewModifier {
    let trigger: T?
    let radius: CGFloat
    @State private var lit = false
    /// How strong the wash is at its start.
    private static var strength: Double { 0.22 }

    func body(content: Content) -> some View {
        content
            .overlay { FlashWash(lit: lit, tint: GlassInk.live.opacity(Self.strength), radius: radius) }
            .onChange(of: trigger) { _, new in
                guard new != nil else { return }
                lit = true
                // Lit for a beat, so the lit frame always draws, then it fades.
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(Motion.press))
                    lit = false
                }
            }
    }
}
