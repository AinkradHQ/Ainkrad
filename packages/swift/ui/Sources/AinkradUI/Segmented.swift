import SwiftUI

public struct CoreSegment<ID: Hashable & Sendable>: Identifiable, Sendable {
    public let id: ID
    public let title: String
    public let symbol: String?
    public init(_ id: ID, _ title: String, symbol: String? = nil) {
        self.id = id
        self.title = title
        self.symbol = symbol
    }
}

/// Segmented control. One tab stop; Left/Right (and Up/Down) move the selection, Home/End jump. States: selected, hover,
/// focus, disabled.
public struct CoreSegmented<ID: Hashable & Sendable>: View {
    let segments: [CoreSegment<ID>]
    @Binding var selection: ID
    let label: String
    /// Stretch to the container's width, the segments sharing it equally.
    let fill: Bool
    @Namespace private var lens

    public init(_ label: String, segments: [CoreSegment<ID>], selection: Binding<ID>, fill: Bool = false) {
        self.label = label
        self.fill = fill
        self.segments = segments
        self._selection = selection
    }

    public var body: some View {
        // Each option is its own glass tile (the section-action look); the picked one lights blue and the light glides.
        HStack(spacing: Space.s2) {
            ForEach(segments) { seg in
                Segment(segment: seg, selected: seg.id == selection, fill: fill, lens: lens) { selection = seg.id }
            }
        }
        .coreSelectionGroup(label, ids: segments.map(\.id), selection: $selection, keys: [.horizontal, .vertical])
    }
}

private struct Segment<ID: Hashable & Sendable>: View {
    @Environment(\.corePalette) private var palette
    let segment: CoreSegment<ID>
    let selected: Bool
    let fill: Bool
    let lens: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s2) {
                if let symbol = segment.symbol {
                    Image(systemName: symbol).coreFont(size: MacTextSize.body, weight: .semibold)
                        .coreBounce(selected)
                        .accessibilityHidden(true)
                }
                Text(segment.title).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
            }
            .padding(.horizontal, Space.s3)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: MacSize.controlMd + 4)
        }
        .buttonStyle(
            CoreControlStyle { label, state in
                label
                    .coreEnterBounce(state.hover)
                    .foregroundStyle(
                        (selected ? Color.white : GlassInk.primary).opacity(selected || state.hover ? 1 : 0.8)
                    )
                    .background {
                        coreShape(Radius.control).fill(
                            state.hover
                                ? GlassInk.adaptive(GlassInk.slate.opacity(0.28), day: GlassInk.wellHover)
                                : selected ? .clear : GlassInk.well)
                    }
                    .background { GlideHighlight(palette.accent.fill, selected: selected, id: "lens", in: lens) }
                    .contentShape(coreShape(Radius.control))
                    .corePress(state.pressed, shade: 0)
                    // The segment is not focusable itself: `state.focused` is the group's focus, shown on the picked one.
                    .coreFocusRing(selected && state.focused, radius: Radius.control)
            }
        )
        .focusable(false)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The selection's light under the picked option of a segmented control or tabs: it glides from option to option with
/// the group's animation. Reduce Motion: it stays under each option and fades.
struct GlideHighlight: View {
    let fill: Color
    let selected: Bool
    let id: String
    let namespace: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduce
    init(_ fill: Color, selected: Bool, id: String, in namespace: Namespace.ID) {
        self.fill = fill
        self.selected = selected
        self.id = id
        self.namespace = namespace
    }
    var body: some View {
        if reduce {
            coreShape(Radius.control).fill(fill.opacity(selected ? 1 : 0))
        } else if selected {
            coreShape(Radius.control).fill(fill).matchedGeometryEffect(id: id, in: namespace)
        }
    }
}

extension View {
    /// A row of options as one tab stop (segmented control, tabs): ← → move the selection (↑ ↓ too with `.vertical` in
    /// `keys`), Home and End jump to the ends, VoiceOver adjusts it, and a change glides on the move ease.
    func coreSelectionGroup<ID: Hashable>(
        _ label: String, ids: [ID], selection: Binding<ID>, keys: Axis.Set = .horizontal
    ) -> some View {
        modifier(SelectionGroup(label: label, ids: ids, selection: selection, keys: keys))
    }
}

private struct SelectionGroup<ID: Hashable>: ViewModifier {
    let label: String
    let ids: [ID]
    @Binding var selection: ID
    let keys: Axis.Set
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .coreDimWhenDisabled(enabled)
            .focusable(enabled)
            .focusEffectDisabled()
            .coreSideKeys { move($0) }
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard keys.contains(.vertical) else { return .ignored }
                return move(press.key == .upArrow ? -1 : 1)
            }
            .onKeyPress(.home) { jump(0) }
            .onKeyPress(.end) { jump(ids.count - 1) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
            .accessibilityAdjustableAction { direction in _ = move(direction == .increment ? 1 : -1) }
            .coreAnimation(Motion.out(Motion.move), value: selection)
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard let i = ids.firstIndex(of: selection) else { return .ignored }
        return jump(min(max(i + step, 0), ids.count - 1))
    }

    private func jump(_ index: Int) -> KeyPress.Result {
        guard ids.indices.contains(index) else { return .ignored }
        selection = ids[index]
        return .handled
    }
}

/// An on/off setting as a whole tile, filling its width (Ahmed, 2026-11-05): its icon, the title and a line, and a small
/// rounded switch at the right that slides and fills with the accent when on. Hover steps the fill; a press shrinks it a
/// little.
public struct GlassToggleTile: View {
    let title: String
    let sub: String
    let symbol: String
    @Binding var isOn: Bool

    public init(_ title: String, sub: String, symbol: String, isOn: Binding<Bool>) {
        self.title = title
        self.sub = sub
        self.symbol = symbol
        self._isOn = isOn
    }

    public var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: symbol)
                    .coreFont(size: MacTextSize.headline + 2, weight: .semibold)
                    .coreBounce(isOn)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                    Text(sub).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.primary.opacity(0.7))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.s2)
                SwitchTrack(size: .small, isOn: isOn)
            }
            .padding(.horizontal, Space.s3).padding(.vertical, Space.s3)
            .frame(maxWidth: .infinity, minHeight: MacSize.controlMd + 4)
        }
        .buttonStyle(
            CoreControlStyle { label, state in
                label
                    .foregroundStyle(GlassInk.primary.opacity(isOn || state.hover ? 1 : 0.8))
                    // A neutral well: the switch carries "on".
                    .background { coreShape(Radius.control).fill(state.hover ? GlassInk.wellHover : GlassInk.well) }
                    .contentShape(coreShape(Radius.control))
                    .corePress(state.pressed, shade: 0)
            }
        )
        .focusable(false)
        .coreAnimation(Motion.out(Motion.ui), value: isOn)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}
