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
/// Home/End jump. Reduce Motion: the selection jumps and fades in place. Value choices use `CoreSegmented(small:)`.
public struct CoreTabs<ID: Hashable & Sendable>: View {
    let tabs: [CoreTab<ID>]
    @Binding var selection: ID
    let label: String
    @Namespace private var glide

    public init(_ label: String, tabs: [CoreTab<ID>], selection: Binding<ID>) {
        self.label = label
        self.tabs = tabs
        self._selection = selection
    }

    public var body: some View {
        HStack(spacing: Space.s1 / 2) {
            ForEach(tabs) { tab in
                TabItem(tab: tab, selected: tab.id == selection, glide: glide) { selection = tab.id }
            }
        }
        .padding(Space.s1 / 2)
        .background(GlassInk.well, in: coreShape(Radius.control + Space.s1 / 2))
        .coreSelectionGroup(label, ids: tabs.map(\.id), selection: $selection)
    }
}

private struct TabItem<ID: Hashable & Sendable>: View {
    let tab: CoreTab<ID>
    let selected: Bool
    let glide: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s1 + 2) {
                Text(tab.title).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                if let count = tab.count {
                    Text(count).coreFont(size: MacTextSize.meta, weight: tab.attention ? .semibold : .regular)
                        .monospacedDigit()
                        .foregroundStyle(tab.attention ? GlassInk.amberInk : GlassInk.secondary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, Space.s3)
            .frame(minHeight: MacSize.controlMd)
        }
        .buttonStyle(
            CoreControlStyle { label, state in
                label
                    // The title's ink; the count keeps its own.
                    .foregroundStyle(GlassInk.primary.opacity(selected || state.hover ? 1 : 0.7))
                    .background { if !selected && state.hover { coreShape(Radius.control).fill(GlassInk.well) } }
                    .background { GlideHighlight(GlassInk.wellHover, selected: selected, id: "tab", in: glide) }
                    .contentShape(coreShape(Radius.control))
                    .corePress(state.pressed, shade: 0)
            }
        )
        .focusable(false)
        .accessibilityLabel(tab.count.map { "\(tab.title), \($0)" } ?? tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
