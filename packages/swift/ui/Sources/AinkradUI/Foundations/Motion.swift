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

// Motion that loops, gated once here so a call site never forgets Reduce Motion. Every loop runs on `PhaseAnimator`
// (`LoopPhase`), never a hand-made `repeatForever`: one of those never ends, and kept its view on screen after removal.
extension View {
    /// Opacity breathing between 1 and 0.6 while `on`, `Motion.tick * 2` each way, ease in and out. The one Reduce Motion
    /// form of every loop: opacity only, never scale or offset. Safe to use on its own for a state that should breathe.
    public func coreBreathing(_ on: Bool = true) -> some View { modifier(Breathing(on: on)) }
    /// A repeating symbol pulse while `active`; under Reduce Motion it breathes in opacity instead (never still).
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

private struct Breathing: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        // Breathing is the Reduce Motion form itself, so it runs then too (opacity only). Drawn from the clock at a gentle
        // rate: an endless animation redrew the whole window at 120 Hz while anything worked (2026-12-13).
        TimelineView(.animation(minimumInterval: Motion.loopFrame, paused: !on)) { time in
            content.opacity(on ? Self.opacity(at: time.date) : 1)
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
    /// One soft wash of the live hue over the view, fading out over `Motion.flash`, each time `trigger` changes to a
    /// new value (a terminal's bell); never a loop. Under Reduce Motion it is the same fade.
    public func coreFlash<T: Equatable>(_ trigger: T?, radius: CGFloat = Radius.control) -> some View {
        modifier(FlashOnce(trigger: trigger, radius: radius))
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
            .overlay {
                coreShape(radius).fill(GlassInk.live.opacity(lit ? Self.strength : 0)).allowsHitTesting(false)
            }
            .onChange(of: trigger) { _, new in
                guard new != nil else { return }
                lit = true
                withAnimation(.easeOut(duration: Motion.flash)) { lit = false }
            }
    }
}
