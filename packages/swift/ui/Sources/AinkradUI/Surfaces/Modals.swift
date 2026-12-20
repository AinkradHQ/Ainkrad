import SwiftUI

/// One choice in a confirmation or a modal card.
public struct ConfirmChoice: Identifiable {
    /// The same on every redraw: the label, unless the caller passes one.
    public let id: String
    public let label: String
    public let symbol: String
    public let destructive: Bool
    /// The lead choice of a `ModalCard`: it answers Return (the first choice when none is).
    public let primary: Bool
    public let run: @MainActor () -> Void
    public init(
        _ label: String, symbol: String, destructive: Bool = false, primary: Bool = false, id: String? = nil,
        run: @escaping @MainActor () -> Void = {}
    ) {
        self.id = id ?? label
        self.label = label
        self.symbol = symbol
        self.destructive = destructive
        self.primary = primary
        self.run = run
    }
}

/// Every confirmation in the app (Ahmed, 2026-11-05: visual, animated, keyboard driven): a coloured icon tile, a large
/// title and the consequence, then the choices as glass tiles with their keys. ← → (and Tab) move between choices,
/// Return runs the highlighted one, Esc cancels, ⌘Return runs the last (the confirm) at once. The first choice is the
/// safe one and starts highlighted, so Return alone never destroys anything. The card takes keyboard focus while it is up.
public struct ConfirmCard: View {
    let title: String
    let message: String
    let symbol: String
    let choices: [ConfirmChoice]
    let cancel: () -> Void
    @State private var selected = 0
    @FocusState private var focused: Bool

    public init(
        title: String, message: String, symbol: String? = nil, choices: [ConfirmChoice], cancel: @escaping () -> Void
    ) {
        self.title = title
        self.message = message
        self.choices = choices
        self.cancel = cancel
        self.symbol =
            symbol ?? (choices.contains(where: \.destructive) ? "exclamationmark.triangle" : "questionmark.circle")
    }

    /// The key shown on choice `index`: esc on the first (the way back), ⌘⏎ on the last (the confirm, at once). Return
    /// alone runs the highlighted choice, which starts on the first, so no tile carries a bare ⏎.
    static func key(_ index: Int, of choices: [ConfirmChoice]) -> ModalKey? {
        if index == 0 { return .cancel }
        return index == choices.count - 1 ? .command : nil
    }

    public var body: some View {
        ModalCardLayout(
            title: title, message: message, symbol: symbol,
            hue: choices.contains(where: \.destructive) ? .red : .accent
        ) {
            ForEach(Array(choices.enumerated()), id: \.element.id) { i, c in
                ChoiceTile(choice: c, on: i == selected, keys: Self.key(i, of: choices)?.label) { c.run() }
                    .onHover { if $0 { selected = i } }
            }
        } footer: {
            Text("\(coreArrowKeys()) choose · ⏎ run the highlighted · esc cancel", bundle: .module).coreFont(
                size: MacTextSize.meta
            )
            .foregroundStyle(GlassInk.secondary.opacity(0.8))
        }
        .animation(Motion.out(Motion.hover), value: selected)
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { focused = true }
        // The tiles mirror in a right-to-left layout, so the arrows swap with them.
        .coreSideKeys { move($0) }
        // Tab and Shift-Tab (backtab) go round the choices; the card keeps the keys while it is up.
        .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { press in
            move(press.key == .tab && !press.modifiers.contains(.shift) ? 1 : -1, wrap: true)
        }
        .onKeyPress(keys: [.return, .keypadEnter]) { press in
            let i = press.modifiers.contains(.command) ? choices.count - 1 : selected
            guard choices.indices.contains(i) else { return .ignored }
            choices[i].run()
            return .handled
        }
        .coreEscape {
            cancel()
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func move(_ step: Int, wrap: Bool = false) -> KeyPress.Result {
        let n = choices.count
        guard n > 0 else { return .ignored }
        selected = wrap ? (selected + step + n) % n : min(max(selected + step, 0), n - 1)
        return .handled
    }
}

/// A modal that stands in for content (a terminal that needs Touch ID, one that ended): the confirmation card's look.
/// While it has focus (it takes it when it appears) the primary choice answers Return, the others ⌘1, ⌘2… (⌘0 the
/// tenth); without focus it claims no keys, so two cards in two panes never fight over Return.
public struct ModalCard: View {
    let title: String
    let message: String
    let note: String?
    let symbol: String
    let hue: Hue
    let choices: [ConfirmChoice]
    @State private var hovered: Int?
    @FocusState private var focused: Bool
    public init(
        title: String, message: String, note: String? = nil, symbol: String, hue: Hue, choices: [ConfirmChoice]
    ) {
        self.title = title
        self.message = message
        self.note = note
        self.symbol = symbol
        self.hue = hue
        self.choices = choices
    }

    /// The key of choice `index`: Return for the lead, then ⌘ and the choice's place among the others, from 1.
    static func key(_ index: Int, lead: Int) -> ModalKey? {
        index == lead ? .primary : .choice(index < lead ? index + 1 : index)
    }

    public var body: some View {
        let lead = choices.firstIndex(where: \.primary) ?? 0
        ModalCardLayout(title: title, message: message, note: note, symbol: symbol, hue: hue) {
            ForEach(Array(choices.enumerated()), id: \.element.id) { i, c in
                let key = Self.key(i, lead: lead)
                ChoiceTile(choice: c, on: hovered == nil ? i == lead : hovered == i, keys: key?.label) { c.run() }
                    .keyboardShortcut(focused ? key?.shortcut : nil)
                    .onHover { hovered = $0 ? i : nil }
            }
        } footer: {
            EmptyView()
        }
        .animation(Motion.out(Motion.hover), value: hovered)
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { focused = true }
        .accessibilityElement(children: .contain)
    }
}

/// The card both modals draw: the icon tile bouncing in, the title, the message and an optional note rising in, the
/// choices in a row, then a footer, on a shadowed panel.
private struct ModalCardLayout<Tiles: View, Footer: View>: View {
    let title: String
    let message: String
    var note: String?
    let symbol: String
    let hue: Hue
    @ViewBuilder let tiles: Tiles
    @ViewBuilder let footer: Footer
    @State private var shown = false

    init(
        title: String, message: String, note: String? = nil, symbol: String, hue: Hue,
        @ViewBuilder tiles: () -> Tiles, @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.message = message
        self.note = note
        self.symbol = symbol
        self.hue = hue
        self.tiles = tiles()
        self.footer = footer()
    }

    var body: some View {
        VStack(spacing: Space.s4) {
            IconTile(symbol, hue: hue, size: 64, bounce: shown)
            VStack(spacing: Space.s2) {
                Text(title).coreFont(size: MacTextSize.large + 4, weight: .bold).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(message).foregroundStyle(GlassInk.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .coreRise(shown, 1)
            HStack(spacing: Space.s2) { tiles }
                .coreRise(shown, 2)
            footer
        }
        .foregroundStyle(GlassInk.primary)
        .padding(Space.s6)
        .frame(width: Space.s8 * 14)
        .corePanel(radius: Radius.pane + Space.s1, padding: 0)
        .shadow(color: GlassInk.shade(0.35), radius: 40, y: 16)
        .coreModalEntrance()
        .onAppear { shown = true }
    }
}

/// A choice as a glass tile: icon, label and its key, lit when highlighted (red when destructive).
public struct ChoiceTile: View {
    let choice: ConfirmChoice
    let on: Bool
    let keys: String?
    let run: () -> Void
    @Environment(\.corePalette) private var palette
    public init(choice: ConfirmChoice, on: Bool, keys: String?, run: @escaping () -> Void) {
        self.choice = choice
        self.on = on
        self.keys = keys
        self.run = run
    }
    public var body: some View {
        let hue: Hue = choice.destructive ? .red : .accent
        Button(action: run) {
            HStack(spacing: Space.s2) {
                Image(systemName: choice.symbol).coreFont(size: MacTextSize.body, weight: .semibold)
                    .coreEnterBounce(on)
                Text(choice.label).coreFont(size: MacTextSize.body, weight: .semibold)
                if let keys { KeycapChip(keys, style: .choice(lit: on)) }
            }
            .foregroundStyle(on ? .white : GlassInk.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                // By day the white label needs a strong fill: a 0.6 tint over white is a washed 2.6:1.
                on ? palette.fill(hue) : GlassInk.well,
                in: coreShape(Radius.control)
            )
            .animation(Motion.out(Motion.hover), value: on)
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(CoreControlStyle { label, state in label.corePress(state.pressed, shade: 0) })
        .accessibilityLabel(choice.label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The header every dialog shares: its icon tile (bouncing in), a big title, and an optional close at the right. With
/// no `symbol` it is the title alone (a sheet that opens on a picture of its own); `subtitle` is one quiet line under
/// the title.
public struct ModalHeader: View {
    let title: String
    let symbol: String?
    let hue: Hue
    let subtitle: String?
    let close: (() -> Void)?
    @State private var shown = false
    public init(
        _ title: String, symbol: String?, hue: Hue = .accent, subtitle: String? = nil, close: (() -> Void)? = nil
    ) {
        self.title = title
        self.symbol = symbol
        self.hue = hue
        self.subtitle = subtitle
        self.close = close
    }
    public var body: some View {
        HStack(spacing: Space.s3) {
            if let symbol { IconTile(symbol, hue: hue, size: 44, bounce: shown) }
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title).coreFont(size: symbol == nil ? MacTextSize.large : MacTextSize.large + 2, weight: .bold)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Space.s2)
            if let close { CoreIconButton(symbol: "xmark", label: "Close", action: close) }
        }
        .onAppear { shown = true }
    }
}

/// The panel of a dialog drawn over the shell (not a system sheet): a title and the content on a rounded glass panel.
public struct CoreDialogPanel<Content: View>: View {
    let title: String
    let symbol: String
    let hue: Hue
    let width: CGFloat
    let content: Content
    @Environment(\.corePalette) private var palette

    public init(
        _ title: String, symbol: String, hue: Hue = .accent, width: CGFloat = Space.s8 * 15,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.symbol = symbol
        self.hue = hue
        self.width = width
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            // An empty title leaves the header to the content (a sheet with its own hero).
            if !title.isEmpty { ModalHeader(title, symbol: symbol, hue: hue) }
            content
        }
        .foregroundStyle(palette.text)
        .coreFont(size: MacTextSize.body)
        .corePanel(radius: Radius.pane, padding: Space.s6)
        .frame(width: width)
        .shadow(color: GlassInk.shade(0.3), radius: 34, y: 14)
        .coreModalEntrance()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// One action of a state card or dialog footer. `enabled: false` greys it out and its key does nothing (Add Host while
/// the address can't be read).
public struct CoreAction {
    let title: String
    let key: ModalKey?
    let enabled: Bool
    let run: () -> Void
    public init(_ title: String, key: ModalKey? = nil, enabled: Bool = true, run: @escaping () -> Void) {
        self.title = title
        self.key = key
        self.enabled = enabled
        self.run = run
    }
}

/// The one dialog footer: the way back on the left (`Cancel esc` unless the caller names another action), the main action on
/// the right with its key. `danger` makes the primary the red button; `busy` keeps the label and breathes the button, and
/// ignores a second press. Keys: `.cancel` (esc), `.primary` (⏎), `.command` (⌘⏎, for an action that removes something).
public struct CoreDialogFooter: View {
    let cancel: CoreAction?
    let primary: CoreAction?
    let alternate: CoreAction?
    let danger: Bool
    let busy: Bool
    let centered: Bool
    /// `alternate` is a second, quieter action just left of the primary (for example "Try again" beside the real fix).
    /// `centered` keeps the buttons together in the middle, under centred words (a state card).
    public init(
        cancel: CoreAction?, primary: CoreAction?, alternate: CoreAction? = nil, danger: Bool = false,
        busy: Bool = false, centered: Bool = false
    ) {
        self.centered = centered
        self.alternate = alternate
        self.cancel = cancel
        self.primary = primary
        self.danger = danger
        self.busy = busy
    }
    public var body: some View {
        HStack(spacing: Space.s2) {
            if let cancel {
                Button(cancel.title, action: cancel.run).buttonStyle(CoreButtonStyle(.secondary))
                    .modifier(OptionalKey(key: cancel.key)).disabled(!cancel.enabled)
            }
            if !centered { Spacer(minLength: Space.s3) }
            if let alternate {
                Button(alternate.title) { if !busy { alternate.run() } }.buttonStyle(CoreButtonStyle(.secondary))
                    .modifier(OptionalKey(key: alternate.key)).disabled(!alternate.enabled)
            }
            if let primary {
                Button(primary.title) { if !busy { primary.run() } }
                    .buttonStyle(CoreButtonStyle(danger ? .danger : .prominent, busy: busy))
                    .modifier(OptionalKey(key: primary.key)).disabled(!primary.enabled)
            }
        }
    }
}

private struct OptionalKey: ViewModifier {
    let key: ModalKey?
    @ViewBuilder func body(content: Content) -> some View {
        if let key { content.coreShortcut(key) } else { content }
    }
}
