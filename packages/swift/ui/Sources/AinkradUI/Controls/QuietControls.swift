import SwiftUI

/// The gap between a quiet control's symbol and its words.
private let symbolGap: CGFloat = Space.s1 + 2
/// The quiet picker's chevron: smaller than its words, so the value leads.
private let chevronSize: CGFloat = MacTextSize.meta - 2
/// The quiet picker's height: a little taller than a small control, so its hover fill clears the words.
private let quietHeight: CGFloat = MacSize.controlSm + 2

/// A quiet dropdown inside a sentence or a toolbar: a symbol, its value and a small chevron; a fill only on hover.
/// Opens the glass dropdown with `items`.
public struct CoreQuietPicker: View {
    let symbol: String
    let mark: String?
    let label: String?
    let title: String
    let help: String
    let items: () -> [CoreDropdownItem]
    @State private var hover = false

    /// `mark`: a provider's mark (`AgentMark`) drawn in place of `symbol`, when it has one. `label`: what the value
    /// is ("Mode"), said quietly before it, so three pickers that all read "Auto" can be told apart.
    public init(
        symbol: String, mark: String? = nil, label: String? = nil, title: String, help: String,
        items: @escaping () -> [CoreDropdownItem]
    ) {
        self.symbol = symbol
        self.mark = mark
        self.label = label
        self.title = title
        self.help = help
        self.items = items
    }

    public var body: some View {
        CoreDropdown(items: items()) {
            HStack(spacing: symbolGap) {
                if let mark, AgentMark.has(mark) {
                    AgentMark(mark).frame(width: MacTextSize.meta, height: MacTextSize.meta)
                        .foregroundStyle(GlassInk.secondary)
                } else {
                    Image(systemName: symbol).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                }
                if let label {
                    Text(label).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                }
                Text(title).coreFont(size: MacTextSize.detail, weight: .medium).foregroundStyle(GlassInk.primary)
                Image(systemName: "chevron.down").coreFont(size: chevronSize, weight: .semibold)
                    .foregroundStyle(GlassInk.tertiary)
            }
            .padding(.horizontal, Space.s2)
            .frame(height: quietHeight)
            .background(hover ? GlassInk.dimHover : .clear, in: coreShape(Radius.control))
            .contentShape(coreShape(Radius.control))
            .onHover { hover = $0 }
        }
        .help(help)
        // VoiceOver read the symbols ("Cpu Chip, Go Down") when a compact picker has no title (2026-12-26 live pass).
        .accessibilityLabel(help)
        .accessibilityValue(title)
    }
}

/// A quiet symbol and words in a toolbar row, like a prompt box's tools: not a control, a fact.
public struct CoreToolLabel: View {
    let symbol: String
    let title: String

    public init(symbol: String, title: String) {
        self.symbol = symbol
        self.title = title
    }

    public var body: some View {
        HStack(spacing: symbolGap) {
            Image(systemName: symbol).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
            Text(title).coreFont(size: MacTextSize.detail, weight: .medium).foregroundStyle(GlassInk.secondary)
        }
        .lineLimit(1)
        .padding(.horizontal, Space.s2)
    }
}

/// A compact filter beside a search field: the current choice and quiet up/down chevrons on the field surface, as wide
/// as its words. Opens the glass dropdown with `items`. A form's choice is `CoreSelect`.
public struct CoreFilterDropdown: View {
    let title: String
    let items: [CoreDropdownItem]

    public init(_ title: String, items: [CoreDropdownItem]) {
        self.title = title
        self.items = items
    }

    public var body: some View {
        CoreDropdown(items: items) {
            HStack(spacing: symbolGap) {
                Text(title).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").coreFont(size: MacTextSize.meta)
                    .foregroundStyle(GlassInk.tertiary)
            }
            .coreFont(size: MacTextSize.body, weight: .medium)
            .foregroundStyle(GlassInk.primary)
            .padding(.horizontal, Space.s3)
            .frame(height: MacSize.controlMd)
            .coreFieldSurface()
            .fixedSize()
        }
    }
}

/// The chevron of something that folds open: closed it points right, open it turns down. Its colour comes from around
/// it. `heading` draws it from `chevron.down`, a little wider, as a group heading's.
public struct CoreDisclosureChevron: View {
    let open: Bool
    let heading: Bool

    public init(open: Bool, heading: Bool = false) {
        self.open = open
        self.heading = heading
    }

    public var body: some View {
        Image(systemName: heading ? "chevron.down" : "chevron.right")
            .coreFont(size: MacTextSize.meta, weight: .semibold)
            .rotationEffect(.degrees(heading ? (open ? 0 : -90) : (open ? 90 : 0)))
    }
}
