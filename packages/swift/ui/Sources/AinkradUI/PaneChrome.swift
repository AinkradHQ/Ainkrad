import SwiftUI

/// One pane: the frame and its content. No head and no footer (Ahmed, 2026-11-05): its title and actions live in its tab
/// in the top bar.
public struct CorePaneChrome<Content: View>: View {
    let title: String
    let sub: String?
    let content: Content

    public init(title: String, sub: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.sub = sub
        self.content = content()
    }

    /// The pane is the one frame holding its content on the Look's background, unless the content draws its own
    /// (`paneDrawsOwnBackground`).
    public var body: some View {
        PaneFrame {
            // Content takes exactly the pane's frame and never spills over a neighbour.
            content.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(sub.map { "\(title), \($0)" } ?? title)
    }
}

/// The pane's frame, following what its content asks for (`PaneLookKey`).
private struct PaneFrame<Content: View>: View {
    let content: Content
    @State private var ask: PaneLook = .inherit
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }
    var body: some View {
        // One structure whatever the content asks for: a branch here would rebuild the content (and tear down a
        // terminal's AppKit view) when its preference arrives.
        content.coreFrame(radius: Radius.pane, fill: ask != .own)
            .onPreferenceChange(PaneLookKey.self) { ask = $0 }
    }
}

/// Square icon button: a glyph on a rounded rectangle that lights on hover and shows the focus look.
public struct CoreIconButton: View {
    let symbol: String
    let label: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    public init(symbol: String, label: String, selected: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.selected = selected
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
                label
                    .background(
                        selected ? GlassInk.selection : state.hover ? GlassInk.dimHover : .clear,
                        in: coreShape(Radius.control)
                    )
                    .contentShape(coreShape(Radius.control))
                    .corePress(state.pressed, shade: 0)
                    .coreFocusRing(state.focused, radius: Radius.control)
            }
        )
        .coreDimWhenDisabled(enabled)
        .focusEffectDisabled()
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A keyboard key as text on a small rounded rectangle (launcher footer, shortcut list).
public struct CoreKeycap: View {
    let keys: String
    @Environment(\.corePalette) private var palette
    public init(_ keys: String) { self.keys = keys }
    public var body: some View {
        KeycapChip(keys, style: .plain).foregroundStyle(palette.text2).accessibilityLabel(keys)
    }
}

/// The one keycap chip: on a button (`coreShortcut`), on a modal's choice tile, or on its own (`CoreKeycap`). The ink
/// comes from around it.
struct KeycapChip: View {
    enum Style {
        /// On a button; `solid` when the button is a filled tile.
        case button(solid: Bool)
        /// On a choice tile; `lit` when the tile is highlighted.
        case choice(lit: Bool)
        case plain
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
        case .plain:
            Text(keys).coreFont(size: MacTextSize.meta, weight: .medium)
                .padding(.horizontal, Space.s2)
                .frame(minWidth: MacSize.chip, minHeight: MacSize.chip)
                .background(GlassInk.dim, in: coreShape(Radius.chip))
        }
    }
}
