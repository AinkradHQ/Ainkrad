import SwiftUI

/// Interaction states a component can be shown in. Real input drives them; the gallery forces them.
public enum CoreInteraction: Sendable, Hashable { case hover, pressed, focused }

extension EnvironmentValues {
    /// Gallery and previews only: pins a component to hover, pressed or focused.
    @Entry public var coreForcedInteraction: CoreInteraction? = nil
}

/// What a control shows right now: the pointer over it, a press, keyboard focus.
struct CoreControlState: Equatable {
    var hover = false
    var pressed = false
    var focused = false
}

/// Resolves a control's state and hands it to `content`: the pointer is tracked here, `pressed` and `focused` are the
/// control's own, and `coreForcedInteraction` (the gallery) pins any of the three. Hover eases on the hover curve.
struct CoreControl<Content: View>: View {
    var pressed = false
    var focused = false
    @ViewBuilder let content: (CoreControlState) -> Content
    @Environment(\.coreForcedInteraction) private var forced
    @State private var hovering = false

    var body: some View {
        let state = CoreControlState(
            hover: hovering || forced == .hover, pressed: pressed || forced == .pressed,
            focused: focused || forced == .focused)
        content(state)
            .animation(Motion.out(Motion.hover), value: state.hover)
            .onHover { hovering = $0 }
    }
}

/// The ButtonStyle behind AinkradUI's buttons, tiles and rows: it resolves the state (the button's press, and keyboard
/// focus only while the keyboard is navigating, see `CoreInputMode`) and hands it with the label to `chrome`, which draws
/// the control's own fills.
struct CoreControlStyle<Chrome: View>: ButtonStyle {
    let chrome: @MainActor (ButtonStyleConfiguration.Label, CoreControlState) -> Chrome
    init(@ViewBuilder _ chrome: @escaping @MainActor (ButtonStyleConfiguration.Label, CoreControlState) -> Chrome) {
        self.chrome = chrome
    }
    func makeBody(configuration: Configuration) -> some View {
        ControlStyleBody(configuration: configuration, chrome: chrome)
    }
}

private struct ControlStyleBody<Chrome: View>: View {
    let configuration: ButtonStyleConfiguration
    let chrome: @MainActor (ButtonStyleConfiguration.Label, CoreControlState) -> Chrome
    @Environment(\.isFocused) private var isFocused
    var body: some View {
        CoreControl(pressed: configuration.isPressed, focused: CoreInputMode.showsFocus(isFocused)) {
            chrome(configuration.label, $0)
        }
    }
}

extension View {
    /// The press every control shares: it shrinks to `scale` on the press curve. Under Reduce Motion it keeps its size and
    /// darkens instead, inside a rounded rectangle of radius `shade` (nothing when nil).
    func corePress(_ pressed: Bool, scale: CGFloat = 0.97, shade: CGFloat?) -> some View {
        modifier(PressEffect(pressed: pressed, scale: scale, shade: shade))
    }
}

private struct PressEffect: ViewModifier {
    let pressed: Bool
    let scale: CGFloat
    let shade: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content
            .overlay {
                if let shade {
                    coreShape(shade).fill(.black.opacity(pressed && reduce ? 0.18 : 0)).allowsHitTesting(false)
                }
            }
            .scaleEffect(pressed && !reduce ? scale : 1)
            .coreAnimation(Motion.press(Motion.press), value: pressed)
    }
}

extension View {
    /// The disabled look every control shares.
    public func coreDimWhenDisabled(_ enabled: Bool) -> some View { modifier(DimWhenDisabled(enabled: enabled)) }

    /// Keyboard focus without a ring (Ahmed, 2026-11-05; D6): the lifted fill and a 1 pt lift.
    /// Reduce Motion: no lift. One implementation, so every control that calls it answers focus the same way.
    public func coreFocusLift(_ show: Bool, radius: CGFloat) -> some View {
        modifier(CoreFocusLook(show: show, radius: radius))
    }

    /// Puts the cursor in a field as it appears, and again a moment later: a field shown by a menu command or its
    /// key (⌘K) got no cursor when it asked only at once, while the menu bar was still answering (2027-01-01 and
    /// 01-02 walks).
    public func coreTypesOnAppear(_ typing: FocusState<Bool>.Binding) -> some View {
        onAppear { typing.wrappedValue = true }
            .task {
                guard (try? await Task.sleep(for: .milliseconds(80))) != nil else { return }
                typing.wrappedValue = true
            }
    }

    /// The shape the keyboard focus effect draws, on the Mac; iOS has no focus effect.
    func coreFocusShape(_ radius: CGFloat) -> some View {
        #if os(macOS)
        contentShape(.focusEffect, coreShape(radius))
        #else
        self
        #endif
    }
}

/// Disabled dims the control to half, not its helper text.
private struct DimWhenDisabled: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View { content.opacity(enabled ? 1 : 0.5) }
}

private struct CoreFocusLook: ViewModifier {
    let show: Bool
    let radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content
            .overlay {
                coreShape(radius).fill(.white.opacity(show ? 0.14 : 0)).allowsHitTesting(false)
            }
            .offset(y: show && !reduce ? -1 : 0)
            .animation(Motion.out(Motion.hover), value: show)
    }
}

extension View {
    /// Hidden buttons that only carry keyboard shortcuts: unseen, unclickable, out of VoiceOver's way, and live only
    /// while `active` (the screen's window is the focused one), so a key never reaches a window in the background.
    public func coreHiddenShortcuts(active: Bool) -> some View {
        disabled(!active).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }
}
