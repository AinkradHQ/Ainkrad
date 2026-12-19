import SwiftUI

public enum CoreButtonKind: Sendable {
    case prominent, secondary, plain, danger
    /// Red ink and a red outline on a quiet fill: Delete, Revoke, Disconnect where a solid red tile would shout.
    case quietDanger
    /// The one green button of an app whose design gives its main "make one" action green (Lore's New Note).
    case create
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
    let segment: ButtonSegment
    let selected: Bool
    /// `selected` lights a plain or secondary button with the selection fill, for one that is on (an open panel's icon).
    public init(
        _ kind: CoreButtonKind = .secondary, size: CoreButtonSize = .medium, busy: Bool = false, selected: Bool = false
    ) {
        self.init(kind, size: size, busy: busy, segment: .whole, selected: selected)
    }
    init(_ kind: CoreButtonKind, size: CoreButtonSize, busy: Bool, segment: ButtonSegment, selected: Bool = false) {
        self.kind = kind
        self.size = size
        self.busy = busy
        self.segment = segment
        self.selected = selected
    }
    public func makeBody(configuration: Configuration) -> some View {
        CoreControlStyle { label, state in
            CoreButtonBody(
                label: label, state: state, kind: kind, size: size, busy: busy, segment: segment, selected: selected)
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

private struct CoreButtonBody<Label: View>: View {
    let label: Label
    let state: CoreControlState
    let kind: CoreButtonKind
    let size: CoreButtonSize
    let busy: Bool
    let segment: ButtonSegment
    var selected = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.coreKeycap) private var keycap
    @Environment(\.corePalette) private var palette

    var body: some View {
        let solid = kind == .prominent || kind == .danger || kind == .create
        let ink = kind.ink(palette)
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
        .background {
            ButtonFill(kind: kind, radius: size.radius, hover: state.hover, segment: segment, selected: selected)
        }
        .modifier(SegmentStates(state: state, radius: size.radius, segment: segment))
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
    var segment = ButtonSegment.whole
    var selected = false

    var body: some View {
        let shape = segment.shape(radius)
        if selected && (kind == .plain || kind == .secondary) {
            shape.fill(GlassInk.selection)
        } else {
            fill(shape)
        }
    }

    @ViewBuilder private func fill(_ shape: AnyShape) -> some View {
        switch kind {
        case .prominent: shape.fill(palette.accent.buttonFill.opacity(hover ? 0.9 : 1))
        case .danger: shape.fill(GlassInk.red.opacity(hover ? 0.9 : 1))
        case .create: shape.fill(GlassInk.green.opacity(hover ? 0.9 : 1))
        case .secondary: shape.fill(hover ? GlassInk.wellHover : GlassInk.well)
        case .plain: shape.fill(hover ? GlassInk.wellHover : .clear)
        // Quiet danger: red words, a tint only on hover.
        case .quietDanger: shape.fill(hover ? GlassInk.redWash : .clear)
        }
    }
}

/// Which part of a button a body draws: the whole button, or one side of a `CoreSplitButton`. The sides keep their
/// outer corners round and meet with square ones.
enum ButtonSegment {
    case whole, main, menu

    func shape(_ r: CGFloat) -> AnyShape {
        self == .whole ? AnyShape(coreShape(r)) : AnyShape(SideShape(radius: r, segment: self))
    }
}

/// A side of the split button: the whole button's own rounded rectangle, run on past the inner edge and cut there, so the
/// outer corners are exactly the button's and the inner ones square.
private struct SideShape: Shape {
    let radius: CGFloat
    let segment: ButtonSegment
    func path(in rect: CGRect) -> Path {
        let longer = CGRect(
            x: segment == .menu ? rect.minX - radius : rect.minX, y: rect.minY, width: rect.width + radius,
            height: rect.height)
        return coreShape(radius).path(in: longer).intersection(Path(rect))
    }
}

/// Focus and press. A whole button lifts 1 pt on focus and shrinks on press (D6). A split button's side can't move on
/// its own without breaking the one shape, so it lightens on focus and darkens on press, inside its own side.
private struct SegmentStates: ViewModifier {
    let state: CoreControlState
    let radius: CGFloat
    let segment: ButtonSegment

    func body(content: Content) -> some View {
        if segment == .whole {
            // Keyboard focus: a lighter fill and a 1 pt lift (D6), no ring.
            content.coreFocusLift(state.focused, radius: radius).corePress(state.pressed, shade: radius)
        } else {
            content.overlay {
                segment.shape(radius)
                    .fill(state.pressed ? .black.opacity(0.18) : .white.opacity(state.focused ? 0.14 : 0))
                    .allowsHitTesting(false)
            }
            .animation(Motion.press(Motion.press), value: state)
        }
    }
}

/// A button with a menu beside it, in one shape: [ + New Terminal ⌘T | ⌄ ]. The main side is a `CoreButtonStyle` button
/// (same fill, ink, sizes, keycap, busy) and runs `action`; the chevron side opens `menu` in the glass `CoreDropdown`.
/// Each side answers the pointer on its own; a 1 pt line in the button's ink parts them. VoiceOver reads two buttons:
/// `title`, and `menuLabel`. Busy applies to the main side only.
public struct CoreSplitButton: View {
    let title: String
    let symbol: String?
    let kind: CoreButtonKind
    let size: CoreButtonSize
    let busy: Bool
    let menu: [CoreDropdownItem]
    let menuLabel: String
    let action: () -> Void
    @State private var open = false
    @Environment(\.corePalette) private var palette
    @Environment(\.isEnabled) private var enabled

    public init(
        _ title: String, symbol: String? = nil, kind: CoreButtonKind = .secondary, size: CoreButtonSize = .medium,
        busy: Bool = false, menu: [CoreDropdownItem], menuLabel: String = "More options",
        action: @escaping () -> Void
    ) {
        self.title = title
        self.symbol = symbol
        self.kind = kind
        self.size = size
        self.busy = busy
        self.menu = menu
        self.menuLabel = menuLabel
        self.action = action
    }

    public var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
            }
            .buttonStyle(CoreButtonStyle(kind, size: size, busy: busy, segment: .main))
            CoreDropdown(items: menu, isPresented: $open) { chevron }
                .help(menuLabel)
                .accessibilityLabel(menuLabel)
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
    }

    /// The menu side: the main side's fill and ink; it holds its pressed shade while the menu is open.
    private var chevron: some View {
        let ink = kind.ink(palette)
        return CoreControl(pressed: open) { state in
            Image(systemName: "chevron.down")
                .coreFont(size: MacTextSize.meta, weight: .semibold)
                .foregroundStyle(ink)
                .frame(minHeight: size.height)
                .padding(.horizontal, size == .small ? Space.s1 : Space.s2)
                .background { ButtonFill(kind: kind, radius: size.radius, hover: state.hover, segment: .menu) }
                // The one separator line the house allows: it is in Ahmed's own design of this button (2026-12-16).
                .overlay(alignment: .leading) {
                    Rectangle().fill(ink.opacity(Hairline.opacity)).frame(width: Hairline.width)
                        .padding(.vertical, size == .small ? Space.s1 : Space.s2)
                }
                .modifier(SegmentStates(state: state, radius: size.radius, segment: .menu))
                .contentShape(ButtonSegment.menu.shape(size.radius))
                .coreDimWhenDisabled(enabled)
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

/// A `CoreButtonStyle` button's look for a control that isn't a plain button, like a `CoreDropdown`'s trigger
/// ("+ Add to Project… ⌄"): the same body (one implementation), with a chevron after the words that says a menu opens.
public struct CoreButtonLabel: View {
    let title: String
    let symbol: String?
    let kind: CoreButtonKind
    let size: CoreButtonSize
    let chevron: Bool

    public init(
        _ title: String, symbol: String? = nil, kind: CoreButtonKind = .secondary, size: CoreButtonSize = .small,
        chevron: Bool = true
    ) {
        self.title = title
        self.symbol = symbol
        self.kind = kind
        self.size = size
        self.chevron = chevron
    }

    public var body: some View {
        CoreControl { state in
            CoreButtonBody(label: words, state: state, kind: kind, size: size, busy: false, segment: .whole)
        }
    }

    private var words: some View {
        HStack(spacing: Space.s1) {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
            if chevron {
                Image(systemName: "chevron.down")
                    .coreFont(size: size == .small ? MacTextSize.micro : MacTextSize.meta, weight: .semibold)
                    .accessibilityHidden(true)
            }
        }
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
        Button(action: action) { IconGlyph(symbol: symbol) }
            .buttonStyle(
                CoreControlStyle { label, state in
                    label.modifier(IconChrome(state: state, selected: selected, destructive: destructive))
                }
            )
            .coreDimWhenDisabled(enabled)
            .focusEffectDisabled()
            .help(label)
            .accessibilityLabel(label)
    }
}

/// A `CoreIconButton`'s look for a control that isn't a plain button, like a `CoreDropdown`'s trigger: the same glyph
/// and chrome (one implementation), so a row of icon controls reads as one.
public struct CoreIconLabel: View {
    let symbol: String
    @Environment(\.isEnabled) private var enabled

    public init(_ symbol: String) { self.symbol = symbol }

    public var body: some View {
        CoreControl { state in
            IconGlyph(symbol: symbol).modifier(IconChrome(state: state, selected: false, destructive: false))
        }
        .coreDimWhenDisabled(enabled)
    }
}

/// The icon controls' glyph, at the square control size.
private struct IconGlyph: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .coreFont(size: MacTextSize.body, weight: .medium)
            .frame(width: MacSize.controlMd, height: MacSize.controlMd)
    }
}

/// The icon controls' states: the glyph bounces on hover and press, the square lights on hover (red for a destructive
/// one), shows selection, presses and lifts for keyboard focus.
private struct IconChrome: ViewModifier {
    let state: CoreControlState
    let selected: Bool
    let destructive: Bool

    func body(content: Content) -> some View {
        content.coreEnterBounce(state.hover).coreEnterBounce(state.pressed)
            // Only a destructive hover sets the ink; otherwise it inherits.
            .foregroundStyle(
                destructive && state.hover
                    ? AnyShapeStyle(GlassInk.redInk) : AnyShapeStyle(HierarchicalShapeStyle.primary)
            )
            .background(
                selected
                    ? GlassInk.selection
                    : state.hover ? (destructive ? GlassInk.redWash : GlassInk.dimHover) : .clear,
                in: coreShape(Radius.control)
            )
            .contentShape(coreShape(Radius.control))
            .corePress(state.pressed, shade: 0)
            .coreFocusLift(state.focused, radius: Radius.control)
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

extension CoreButtonKind {
    /// The accent button's own label, white on the red fill; the glass ink on the wells (dark by day).
    func ink(_ palette: Palette) -> Color {
        switch self {
        case .quietDanger: GlassInk.redInk
        case .prominent: palette.accent.buttonInk
        case .danger: .white
        // Dark green ink on the bright night green; white on the deeper day green (the mockups' `.btn.go`).
        case .create: Self.createInk
        default: GlassInk.primary
        }
    }
}

extension CoreButtonKind {
    static let createInk = GlassInk.adaptive(Color(hex: 0x06210F), day: .white)
}
