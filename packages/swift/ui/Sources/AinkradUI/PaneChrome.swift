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

    /// The pane is the one frame holding its content on the Look's background. The content may replace the Look for its
    /// app, or draw its own background (`paneLook`).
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
    @Environment(\.coreLook) private var appearance
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }
    var body: some View {
        let look: CoreLook =
            switch ask {
            case .look(let l): l
            default: appearance
            }
        // One structure whatever the content asks for: a branch here would rebuild the content (and tear down a
        // terminal's AppKit view) when its preference arrives.
        content.coreFrame(radius: Radius.pane, fill: ask != .own)
            .environment(\.coreLook, look)
            .onPreferenceChange(PaneLookKey.self) { ask = $0 }
    }
}

/// Square icon button: a glyph on a rounded rectangle that lights on hover and shows the focus ring.
public struct CoreIconButton: View {
    let symbol: String
    let label: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.corePalette) private var palette
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @State private var hovering = false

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
                .background(
                    selected ? palette.navActive : hovering ? palette.uDimHover : .clear, in: coreShape(Radius.control)
                )
                .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(CoreTilePress())
        .coreDimWhenDisabled(enabled)
        .focused($focused)
        .focusEffectDisabled()
        .coreFocusRing(focused && CoreInputMode.shared.navigating, radius: Radius.control)
        .onHover { hovering = $0 }
        .animation(Motion.out(Motion.hover), value: hovering)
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
        Text(keys)
            .coreFont(size: MacTextSize.meta, weight: .medium)
            .foregroundStyle(palette.text2)
            .padding(.horizontal, Space.s2)
            .frame(minWidth: MacSize.chip, minHeight: MacSize.chip)
            .background(palette.uDim, in: coreShape(Radius.chip))
            .accessibilityLabel(keys)
    }
}
