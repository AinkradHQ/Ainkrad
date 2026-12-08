import SwiftUI

public struct CoreTab<ID: Hashable & Sendable>: Identifiable, Sendable {
    public let id: ID
    public let title: String
    /// A count after the name ("3"), quiet; `attention` draws it in the amber of something waiting on you.
    public let count: String?
    public let attention: Bool
    public init(_ id: ID, _ title: String, count: String? = nil, attention: Bool = false) {
        self.id = id
        self.title = title
        self.count = count
        self.attention = attention
    }
}

/// Top tabs of a pane: text tabs in a rounded track, the selection glides between them. One tab stop; Left/Right move,
/// Home/End jump. Reduce Motion: the selection jumps and fades in place.
public struct CoreTabs<ID: Hashable & Sendable>: View {
    let tabs: [CoreTab<ID>]
    @Binding var selection: ID
    let label: String
    /// Text tabs with no track, for a side panel's head: the picked one sits on a quiet fill (AI Sessions panel, 2026-12-01).
    let quiet: Bool
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @Namespace private var glide

    public init(_ label: String, tabs: [CoreTab<ID>], selection: Binding<ID>, quiet: Bool = false) {
        self.label = label
        self.tabs = tabs
        self.quiet = quiet
        self._selection = selection
    }

    public var body: some View {
        HStack(spacing: Space.s1 / 2) {
            ForEach(tabs) { tab in
                TabItem(tab: tab, selected: tab.id == selection, quiet: quiet, glide: glide) { selection = tab.id }
            }
        }
        .padding(quiet ? 0 : Space.s1 / 2)
        .background(quiet ? .clear : GlassInk.well, in: coreShape(Radius.control + Space.s1 / 2))
        .coreDimWhenDisabled(enabled)
        .focusable(enabled)
        .focused($focused)
        .focusEffectDisabled()
        .coreSideKeys { move($0) }
        .onKeyPress(.home) { jump(0) }
        .onKeyPress(.end) { jump(tabs.count - 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityAdjustableAction { direction in _ = move(direction == .increment ? 1 : -1) }
        .coreAnimation(Motion.out(Motion.move), value: selection)
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard let i = tabs.firstIndex(where: { $0.id == selection }) else { return .ignored }
        return jump(min(max(i + step, 0), tabs.count - 1))
    }

    private func jump(_ index: Int) -> KeyPress.Result {
        guard tabs.indices.contains(index) else { return .ignored }
        selection = tabs[index].id
        return .handled
    }
}

private struct TabItem<ID: Hashable & Sendable>: View {
    let tab: CoreTab<ID>
    let selected: Bool
    let quiet: Bool
    let glide: Namespace.ID
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s1 + 2) {
                Text(tab.title).coreFont(size: MacTextSize.body, weight: quiet ? .medium : .semibold).lineLimit(1)
                    .foregroundStyle(GlassInk.primary.opacity(selected || hovering ? 1 : 0.7))
                if let count = tab.count {
                    Text(count).coreFont(size: MacTextSize.meta, weight: tab.attention ? .semibold : .regular)
                        .monospacedDigit()
                        .foregroundStyle(tab.attention ? GlassInk.amberInk : GlassInk.secondary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, quiet ? Space.s2 + 2 : Space.s3)
            .frame(minHeight: MacSize.controlMd)
            .background {
                if !selected && hovering { coreShape(Radius.control).fill(GlassInk.well) }
            }
            .background {
                if reduce {
                    coreShape(Radius.control).fill(GlassInk.wellHover.opacity(selected ? 1 : 0))
                } else if selected {
                    coreShape(Radius.control).fill(GlassInk.wellHover).matchedGeometryEffect(id: "tab", in: glide)
                }
            }
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(CoreTilePress())
        .focusable(false)
        .onHover { hovering = $0 }
        .animation(Motion.out(Motion.hover), value: hovering)
        .accessibilityLabel(tab.count.map { "\(tab.title), \($0)" } ?? tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
