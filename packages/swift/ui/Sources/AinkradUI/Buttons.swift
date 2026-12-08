import SwiftUI

public enum CoreButtonKind: Sendable {
    case prominent, secondary, plain, danger
    /// Red ink and a red outline on a quiet fill: Delete, Revoke, Disconnect where a solid red tile would shout.
    case quietDanger
}
public enum CoreButtonSize: Sendable {
    case small, medium, large
    var height: CGFloat {
        switch self {
        case .small: MacSize.controlSm
        case .medium: MacSize.controlMd
        case .large: MacSize.controlLg
        }
    }
    var text: CGFloat { self == .large ? MacTextSize.title : self == .small ? MacTextSize.meta : MacTextSize.body }
    var radius: CGFloat { self == .small ? Radius.chip : Radius.control }
}

/// Prominent (one per card), secondary (glass edge, never reads as plain text) and plain buttons.
/// States: rest, hover, pressed, focus, disabled, busy.
public struct CoreButtonStyle: ButtonStyle {
    let kind: CoreButtonKind
    let size: CoreButtonSize
    let busy: Bool
    public init(_ kind: CoreButtonKind = .secondary, size: CoreButtonSize = .medium, busy: Bool = false) {
        self.kind = kind
        self.size = size
        self.busy = busy
    }
    public func makeBody(configuration: Configuration) -> some View {
        CoreControlStyle { label, state in
            CoreButtonBody(label: label, state: state, kind: kind, size: size, busy: busy)
        }
        .makeBody(configuration: configuration)
    }
}

extension View {
    /// The large button of first run and the failure cards: the AinkradUI button, large, so it shows its key like every
    /// other.
    public func coreGlassButton(prominent: Bool = false) -> some View {
        buttonStyle(CoreButtonStyle(prominent ? .prominent : .secondary, size: .large))
    }
}

private struct CoreButtonBody: View {
    let label: ButtonStyleConfiguration.Label
    let state: CoreControlState
    let kind: CoreButtonKind
    let size: CoreButtonSize
    let busy: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.coreKeycap) private var keycap
    @Environment(\.corePalette) private var palette

    var body: some View {
        // White on the blue and red fills; the glass ink on the wells (dark by day).
        let solid = kind == .prominent || kind == .danger
        let ink: Color =
            kind == .quietDanger
            ? GlassInk.redInk : kind == .prominent ? palette.accent.buttonInk : solid ? .white : GlassInk.primary
        HStack(spacing: Space.s2) {
            label
            // The key that runs this button, shown on it (Ahmed, 2026-11-05 and again 2026-11-21: every action keyboard
            // driven, the key visible).
            if let keycap { KeycapChip(keycap, style: .button(solid: solid)) }
        }
        .help(keycap ?? "")
        .coreFont(size: size.text, weight: .semibold)
        .foregroundStyle(ink)
        .frame(minHeight: size.height)
        .padding(.horizontal, size == .small ? Space.s2 : Space.s3)
        .background { ButtonFill(kind: kind, radius: size.radius, hover: state.hover) }
        // Keyboard focus: a lighter fill and a 1 pt lift (D6), no ring.
        .coreFocusRing(state.focused, radius: size.radius)
        .corePress(state.pressed, shade: size.radius)
        .coreDimWhenDisabled(enabled)
        .coreFocusShape(size.radius)
        // Busy keeps its label ("Starting…") and breathes, in opacity only, so it also works under Reduce Motion.
        .coreBreathing(busy)
        .allowsHitTesting(!busy)
        .accessibilityAddTraits(busy ? .updatesFrequently : [])
        .accessibilityValue(busy ? "Busy" : "")
    }
}

/// Every AinkradUI button is the app-header tile (Ahmed, 2026-11-05: "apply this style of buttons everywhere"): prominent is
/// the accent tile, danger a red one, secondary a quiet well. No outline, glow or scale on hover (D3, Ahmed 2026-11-15):
/// hover is a fill step. Plain buttons stay quiet until hovered.
private struct ButtonFill: View {
    @Environment(\.corePalette) private var palette
    let kind: CoreButtonKind
    let radius: CGFloat
    let hover: Bool

    var body: some View {
        let shape = coreShape(radius)
        switch kind {
        case .prominent: shape.fill(palette.accent.buttonFill.opacity(hover ? 0.9 : 1))
        case .danger: shape.fill(GlassInk.red.opacity(hover ? 0.9 : 1))
        case .secondary: shape.fill(hover ? GlassInk.wellHover : GlassInk.well)
        case .plain: shape.fill(hover ? GlassInk.wellHover : .clear)
        // Quiet danger: red words, a tint only on hover.
        case .quietDanger: shape.fill(GlassInk.red.opacity(hover ? 0.14 : 0))
        }
    }
}

private struct KeycapKey: EnvironmentKey { static let defaultValue: String? = nil }

extension EnvironmentValues {
    /// The key a AinkradUI button shows on itself (set with `coreShortcut`).
    public var coreKeycap: String? {
        get { self[KeycapKey.self] }
        set { self[KeycapKey.self] = newValue }
    }
}

/// The shortcuts every modal uses: Esc for the way back, Return for the main action, ⌘ and a number for the others.
public enum ModalKey: Hashable, Sendable {
    case cancel
    case primary
    /// ⌘⏎: the main action of a dialog that removes something, so Return alone never destroys.
    case command
    /// ⌘1 to ⌘9, then ⌘0 for the tenth, in the number row's order. Use `choice(_:)`: past the tenth there is no key.
    case number(Int)

    /// The key of choice `n` (counted from 1), or nil past the tenth.
    public static func choice(_ n: Int) -> ModalKey? { (1...10).contains(n) ? .number(n) : nil }

    var label: String {
        switch self {
        case .cancel: "esc"
        case .primary: "⏎"
        case .command: "⌘⏎"
        case .number(let n): "⌘\(n % 10)"
        }
    }

    var shortcut: KeyboardShortcut {
        switch self {
        case .cancel: .cancelAction
        case .primary: .defaultAction
        case .command: KeyboardShortcut(.return, modifiers: .command)
        case .number(let n): KeyboardShortcut(KeyEquivalent(Character("\(n % 10)")), modifiers: .command)
        }
    }
}

extension View {
    /// Runs this button with `key` and shows the key on it.
    public func coreShortcut(_ key: ModalKey) -> some View {
        keyboardShortcut(key.shortcut).environment(\.coreKeycap, key.label)
    }
}
