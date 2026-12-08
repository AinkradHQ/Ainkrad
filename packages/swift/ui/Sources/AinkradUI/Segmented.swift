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

/// Segmented control. One tab stop; Left/Right (and Up/Down) move the selection, Home/End jump. States: selected, hover, focus, disabled.
public struct CoreSegmented<ID: Hashable & Sendable>: View {
    let segments: [CoreSegment<ID>]
    @Binding var selection: ID
    let label: String
    /// Stretch to the container's width, the segments sharing it equally.
    let fill: Bool
    /// Small and neutral, in one quiet track: a view switch inside a pane (This Turn / All Changes), not a setting.
    let compact: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.coreForcedInteraction) private var forced
    @FocusState private var focused: Bool
    @Namespace private var lens

    public init(
        _ label: String, segments: [CoreSegment<ID>], selection: Binding<ID>, fill: Bool = false, compact: Bool = false
    ) {
        self.label = label
        self.fill = fill
        self.compact = compact
        self.segments = segments
        self._selection = selection
    }

    public var body: some View {
        // Each option is its own glass tile (the section-action look); the picked one lights blue and the light glides.
        HStack(spacing: compact ? Space.s1 / 2 : Space.s2) {
            ForEach(segments) { seg in
                if compact {
                    CompactSegment(title: seg.title, selected: seg.id == selection, lens: lens) { selection = seg.id }
                } else {
                    Segment(
                        segment: seg, selected: seg.id == selection,
                        focused: focused && seg.id == selection
                            || forced == .focused && seg.id == selection,
                        fill: fill, lens: lens
                    ) { selection = seg.id }
                }
            }
        }
        .padding(compact ? Space.s1 / 2 : 0)
        .background(compact ? GlassInk.well : .clear, in: coreShape(Radius.control))
        .coreDimWhenDisabled(enabled)
        .focusable(enabled)
        .focused($focused)
        .focusEffectDisabled()
        .coreSideKeys { move($0) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.home) { jump(0) }
        .onKeyPress(.end) { jump(segments.count - 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityAdjustableAction { direction in _ = move(direction == .increment ? 1 : -1) }
        .coreAnimation(Motion.out(Motion.move), value: selection)
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard let i = segments.firstIndex(where: { $0.id == selection }) else { return .ignored }
        return jump(min(max(i + step, 0), segments.count - 1))
    }

    private func jump(_ index: Int) -> KeyPress.Result {
        guard segments.indices.contains(index) else { return .ignored }
        selection = segments[index].id
        return .handled
    }
}

/// One option of the compact switch: meta-size text, the picked one on the nav fill (no accent: it changes a view).
private struct CompactSegment: View {
    let title: String
    let selected: Bool
    let lens: Namespace.ID
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.corePalette) private var palette
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title).coreFont(size: MacTextSize.meta, weight: .medium).lineLimit(1)
                .foregroundStyle(GlassInk.primary.opacity(selected || hovering ? 1 : 0.7))
                .padding(.horizontal, Space.s2 + 2).frame(minHeight: MacSize.controlSm + 2)
                .background {
                    if reduce {
                        coreShape(Radius.chip).fill(palette.navActive.opacity(selected ? 1 : 0))
                    } else if selected {
                        coreShape(Radius.chip).fill(palette.navActive).matchedGeometryEffect(id: "lens", in: lens)
                    }
                }
                .contentShape(coreShape(Radius.chip))
        }
        .buttonStyle(CoreTilePress())
        .focusable(false)
        .onHover { hovering = $0 }
        .animation(Motion.out(Motion.hover), value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct Segment<ID: Hashable & Sendable>: View {
    @Environment(\.coreAccent) private var accent
    let segment: CoreSegment<ID>
    let selected: Bool
    /// The container has keyboard focus and this is the picked segment: it shows the hover fill, a lift and a brighter edge.
    let focused: Bool
    let fill: Bool
    let lens: Namespace.ID
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.corePalette) private var palette
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s2) {
                if let symbol = segment.symbol {
                    Image(systemName: symbol).coreFont(size: MacTextSize.body, weight: .semibold)
                        .coreBounce(selected)
                        .coreEnterBounce(hovering)
                        .accessibilityHidden(true)
                }
                Text(segment.title).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
            }
            .foregroundStyle((selected ? Color.white : GlassInk.primary).opacity(selected || hovering ? 1 : 0.8))
            .padding(.horizontal, Space.s3)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: MacSize.controlMd + 4)
            .background {
                coreShape(Radius.control).fill(
                    hovering
                        ? GlassInk.adaptive(GlassInk.slate.opacity(0.28), day: GlassInk.wellHover)
                        : selected ? .clear : GlassInk.well)
            }
            .background {
                // The parent's animation glides the highlight between segments. Reduce Motion: it jumps and its colour fades.
                if reduce {
                    coreShape(Radius.control).fill(GlassInk.accent(accent).opacity(selected ? 1 : 0))
                } else if selected {
                    coreShape(Radius.control).fill(GlassInk.accent(accent))
                        .matchedGeometryEffect(id: "lens", in: lens)
                }
            }
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(CoreTilePress())
        .focusable(false)
        .coreFocusRing(focused && CoreInputMode.shared.navigating, radius: Radius.control, palette: palette)
        .onHover { hovering = $0 }
        .animation(Motion.out(Motion.hover), value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// An on/off setting as a glass tile in the segment look (Ahmed, 2026-11-05): its icon swaps, a small
/// rounded switch slides inside, and it lights blue when on. Hover steps the fill and edge; a press shrinks it a little.
public struct GlassToggleTile: View {
    @Environment(\.coreAccent) private var accent
    let title: String
    let sub: String?
    let symbol: String
    let onSymbol: String
    let fill: Bool
    @Binding var isOn: Bool
    @State private var flipping = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    public init(
        _ title: String, sub: String? = nil, symbol: String, onSymbol: String? = nil, isOn: Binding<Bool>,
        fill: Bool = false
    ) {
        self.title = title
        self.sub = sub
        self.symbol = symbol
        self.onSymbol = onSymbol ?? symbol
        self.fill = fill
        self._isOn = isOn
    }

    public var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: isOn ? onSymbol : symbol)
                    .coreFont(size: sub == nil ? MacTextSize.body : MacTextSize.headline + 2, weight: .semibold)
                    .contentTransition(.symbolEffect(.replace))
                    .coreBounce(isOn)
                    .corePulse(isOn && sub == nil)
                    .frame(width: sub == nil ? nil : 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                    if let sub {
                        Text(sub).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.primary.opacity(0.7))
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if fill { Spacer(minLength: Space.s2) }
                knob
            }
            .foregroundStyle(GlassInk.primary.opacity(isOn || hovering ? 1 : 0.8))
            .padding(.horizontal, Space.s3).padding(.vertical, sub == nil ? 0 : Space.s3)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: MacSize.controlMd + 4)
            .background {
                coreShape(Radius.control)
                    .fill(hovering ? GlassInk.wellHover : GlassInk.well)  // neutral well: the switch carries "on"
            }
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(CoreTilePress())
        .focusable(false)
        .onHover { hovering = $0 }
        .animation(Motion.out(Motion.hover), value: hovering)
        .onChange(of: isOn) { flipping = CoreGlassKnob.flash { flipping = false } }
        .animation(Motion.out(Motion.ui), value: isOn)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    /// A small rounded switch: the knob slides and the track fills.
    private var knob: some View {
        coreShape(Radius.chip).fill(
            isOn ? GlassInk.accent(accent) : GlassInk.adaptive(.white.opacity(0.18), day: GlassInk.dayInk.opacity(0.16))
        )
        .frame(width: 30, height: 18)
        .overlay(alignment: isOn ? .trailing : .leading) {
            CoreGlassKnob(width: 14, height: 14, radius: 4, active: flipping).padding(2)
        }
        .accessibilityHidden(true)
    }
}
