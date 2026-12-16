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

/// Prominent (one per card), secondary (a quiet well, never reads as plain text) and plain buttons.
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
        // The accent button's own label, white on the red fill; the glass ink on the wells (dark by day).
        let solid = kind == .prominent || kind == .danger
        let ink: Color =
            kind == .quietDanger
            ? GlassInk.redInk : kind == .prominent ? palette.accent.buttonInk : solid ? .white : GlassInk.primary
        HStack(spacing: Space.s2) {
            // The icon answers the pointer (the old Core app): it bounces when the pointer enters and when pressed.
            label.coreEnterBounce(state.hover).coreEnterBounce(state.pressed)
            // The key that runs this button, shown on it (Ahmed, 2026-11-05 and again 2026-11-21: every action keyboard
            // driven, the key visible).
            if let keycap { KeycapChip(keycap, style: .button(solid: solid)) }
        }
        .help(keycap ?? "")
        .coreFont(size: size.text, weight: .medium)
        .foregroundStyle(ink)
        .frame(minHeight: size.height)
        .padding(.horizontal, size == .small ? Space.s2 : Space.s3)
        .background { ButtonFill(kind: kind, radius: size.radius, hover: state.hover) }
        // Keyboard focus: a lighter fill and a 1 pt lift (D6), no ring.
        .coreFocusLift(state.focused, radius: size.radius)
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

extension EnvironmentValues {
    /// The key an AinkradUI button shows on itself (set with `coreShortcut`).
    @Entry public var coreKeycap: String? = nil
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

/// Square icon button: a glyph on a rounded rectangle that lights on hover and shows the focus look. `destructive`
/// (End, Delete) stays quiet until hovered, then turns red, so a row of icons reads calm.
public struct CoreIconButton: View {
    let symbol: String
    let label: String
    let selected: Bool
    let destructive: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    public init(
        symbol: String, label: String, selected: Bool = false, destructive: Bool = false,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.label = label
        self.selected = selected
        self.destructive = destructive
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .coreFont(size: MacTextSize.body, weight: .medium)
                .frame(width: MacSize.controlMd, height: MacSize.controlMd)
        }
        .buttonStyle(
            CoreControlStyle { label, state in
                label.coreEnterBounce(state.hover).coreEnterBounce(state.pressed)
                    // Only a destructive hover sets the ink; otherwise it inherits, as before.
                    .foregroundStyle(
                        destructive && state.hover
                            ? AnyShapeStyle(GlassInk.redInk) : AnyShapeStyle(HierarchicalShapeStyle.primary)
                    )
                    .background(
                        selected
                            ? GlassInk.selection
                            : state.hover ? (destructive ? GlassInk.red.opacity(0.14) : GlassInk.dimHover) : .clear,
                        in: coreShape(Radius.control)
                    )
                    .contentShape(coreShape(Radius.control))
                    .corePress(state.pressed, shade: 0)
                    .coreFocusLift(state.focused, radius: Radius.control)
            }
        )
        .coreDimWhenDisabled(enabled)
        .focusEffectDisabled()
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A `CoreIconButton`'s look for a control that isn't a plain button, like a `CoreDropdown`'s trigger: the same
/// size, glyph and hover, so a row of icon controls reads as one.
public struct CoreIconLabel: View {
    let symbol: String
    @State private var hover = false

    public init(_ symbol: String) { self.symbol = symbol }

    public var body: some View {
        Image(systemName: symbol)
            .coreFont(size: MacTextSize.body, weight: .medium)
            .foregroundStyle(GlassInk.primary)
            .frame(width: MacSize.controlMd, height: MacSize.controlMd)
            .background(hover ? GlassInk.dimHover : .clear, in: coreShape(Radius.control))
            .contentShape(coreShape(Radius.control))
            .coreEnterBounce(hover)
            .onHover { hover = $0 }
            .animation(Motion.out(Motion.hover), value: hover)
    }
}

/// A keyboard key as text on a small rounded rectangle (launcher footer, shortcut list).
public struct CoreKeycap: View {
    let keys: String
    @Environment(\.corePalette) private var palette
    public init(_ keys: String) { self.keys = keys }
    public var body: some View {
        KeycapChip(keys, style: .choice(lit: false)).foregroundStyle(palette.text2).accessibilityLabel(keys)
    }
}

/// The one keycap chip: on a button (`coreShortcut`), on a modal's choice tile, or on its own (`CoreKeycap`). The ink
/// comes from around it.
struct KeycapChip: View {
    enum Style {
        /// On a button; `solid` when the button is a filled tile.
        case button(solid: Bool)
        /// On a choice tile (`lit` when the tile is highlighted), and on its own (`CoreKeycap`).
        case choice(lit: Bool)
    }
    let keys: String
    let style: Style
    init(_ keys: String, style: Style) {
        self.keys = keys
        self.style = style
    }

    var body: some View {
        switch style {
        case .button(let solid):
            // fixedSize: a keycap never gives way to its label ("Deny ⌘⌫" drew as "⌘…" on a small button).
            Text(keys).coreFont(size: 10, weight: .medium, design: .rounded).fixedSize()
                .padding(.horizontal, 5).frame(minHeight: 16)
                .background(solid ? .white.opacity(0.2) : GlassInk.lift(0.16), in: coreShape(5))
                .accessibilityHidden(true)
        case .choice(let lit):
            Text(keys).coreFont(size: MacTextSize.meta, weight: .medium, design: .rounded)
                .padding(.horizontal, 6).frame(minHeight: 20)
                .background(lit ? .white.opacity(0.14) : GlassInk.lift(0.14), in: coreShape(Radius.chip))
        }
    }
}

/// The press for card and row buttons: a 0.98 scale on the press curve; Reduce Motion darkens the card instead.
/// `hoverFill` adds the quiet row hover (the tile itself keeps its own well when false).
public struct CoreQuietPressStyle: ButtonStyle {
    let hoverFill: Bool
    public init(hoverFill: Bool = false) { self.hoverFill = hoverFill }
    public func makeBody(configuration: Configuration) -> some View {
        CoreControlStyle { label, state in
            label
                .background {
                    coreShape(Radius.cardMac).fill(hoverFill && state.hover ? GlassInk.well : .clear)
                }
                .corePress(state.pressed, scale: 0.98, shade: Radius.cardMac)
        }
        .makeBody(configuration: configuration)
    }
}
