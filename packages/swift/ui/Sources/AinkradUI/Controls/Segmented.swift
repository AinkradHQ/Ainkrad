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
/// focus, disabled. `small` is a value choice at a setting row's right (Settings: Mode, Send with, Asks first | Allowed,
/// Map | List): one joined track, the picked option on a quiet fill, never the accent.
public struct CoreSegmented<ID: Hashable & Sendable>: View {
    let segments: [CoreSegment<ID>]
    @Binding var selection: ID
    let label: String
    /// Stretch to the container's width, the segments sharing it equally.
    let fill: Bool
    let small: Bool
    @Namespace private var lens

    public init(
        _ label: String, segments: [CoreSegment<ID>], selection: Binding<ID>, fill: Bool = false, small: Bool = false
    ) {
        self.label = label
        self.fill = fill
        self.small = small
        self.segments = segments
        self._selection = selection
    }

    public var body: some View {
        if small { track } else { tiles }
    }

    /// The joined track: the options in one well, the picked one's fill gliding between them.
    private var track: some View {
        HStack(spacing: Space.half) {
            ForEach(segments) { seg in
                TrackSegment(segment: seg, selected: seg.id == selection, lens: lens) { selection = seg.id }
            }
        }
        .padding(Space.half)
        .background(GlassInk.well, in: coreShape(Radius.control + Space.half))
        .coreSelectionGroup(label, ids: segments.map(\.id), selection: $selection, keys: [.horizontal, .vertical])
    }

    private var tiles: some View {
        // Each option is its own glass tile (the section-action look); the picked one lights in the accent and the light glides.
        HStack(spacing: Space.s2) {
            ForEach(segments) { seg in
                Segment(segment: seg, selected: seg.id == selection, fill: fill, lens: lens) { selection = seg.id }
            }
        }
        .coreSelectionGroup(label, ids: segments.map(\.id), selection: $selection, keys: [.horizontal, .vertical])
    }
}

/// One option of the joined track: its words, a quiet fill when picked. VoiceOver reads it as a button that is
/// selected or not, inside the group named by the control's label.
private struct TrackSegment<ID: Hashable & Sendable>: View {
    let segment: CoreSegment<ID>
    let selected: Bool
    let lens: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(segment.title).coreFont(size: MacTextSize.detail, weight: .semibold).lineLimit(1)
                .padding(.horizontal, Space.s2h)
                .frame(minHeight: Space.s6)
        }
        .buttonStyle(
            CoreControlStyle { label, state in
                label
                    .foregroundStyle(GlassInk.primary.opacity(selected || state.hover ? 1 : 0.7))
                    .background { if !selected && state.hover { coreShape(Radius.control).fill(GlassInk.well) } }
                    .background { GlideHighlight(GlassInk.wellHover, selected: selected, id: "track", in: lens) }
                    .contentShape(coreShape(Radius.control))
                    .corePress(state.pressed, shade: 0)
                    .coreFocusLift(selected && state.focused, radius: Radius.control)
            }
        )
        .focusable(false)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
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
                    .coreFocusLift(selected && state.focused, radius: Radius.control)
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
