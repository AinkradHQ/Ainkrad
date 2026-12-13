import SwiftUI

/// List row: leading icon, title, subtitle, trailing state. States: rest, hover, selected, focus, disabled.
public struct CoreRow<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let symbol: String?
    let selected: Bool
    let action: (() -> Void)?
    let trailing: Trailing

    public init(
        _ title: String, subtitle: String? = nil, symbol: String? = nil, selected: Bool = false,
        action: (() -> Void)? = nil, @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.selected = selected
        self.action = action
        self.trailing = trailing()
    }

    public var body: some View {
        if let action {
            Button(action: action) {
                RowBody(title: title, subtitle: subtitle, symbol: symbol, selected: selected, trailing: trailing)
            }
            .buttonStyle(
                CoreControlStyle { label, state in
                    label
                        .background(
                            selected
                                ? GlassInk.selection
                                : state.pressed ? GlassInk.dimHover : state.hover ? GlassInk.dim : GlassInk.card,
                            in: coreShape(Radius.row)
                        )
                        .coreFocusLift(state.focused, radius: Radius.row)
                        .animation(Motion.out(Motion.press), value: state.pressed)
                        .coreFocusShape(Radius.row)
                }
            )
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            RowBody(title: title, subtitle: subtitle, symbol: symbol, selected: selected, trailing: trailing)
        }
    }
}

extension CoreRow where Trailing == EmptyView {
    public init(
        _ title: String, subtitle: String? = nil, symbol: String? = nil, selected: Bool = false,
        action: (() -> Void)? = nil
    ) {
        self.init(title, subtitle: subtitle, symbol: symbol, selected: selected, action: action) { EmptyView() }
    }
}

private struct RowBody<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let symbol: String?
    let selected: Bool
    let trailing: Trailing
    @Environment(\.corePalette) private var palette
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: Space.s3) {
            if let symbol {
                Image(systemName: symbol)
                    .coreFont(size: MacTextSize.title)
                    .foregroundStyle(selected ? palette.navActiveInk : palette.accent.ink)
                    .frame(width: MacSize.controlMd)
                    .coreDimWhenDisabled(enabled)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                // Disabled dims the control (icon, title, trailing), not the helper line under it.
                Text(title).coreFont(size: MacTextSize.headline, weight: .semibold).coreDimWhenDisabled(enabled)
                if let subtitle {
                    Text(subtitle).coreFont(size: MacTextSize.meta).foregroundStyle(palette.text2)
                }
            }
            Spacer(minLength: Space.s2)
            trailing.coreDimWhenDisabled(enabled)
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .frame(maxWidth: .infinity, minHeight: MacSize.controlLg + Space.s2, alignment: .leading)
        .contentShape(coreShape(Radius.row))
    }
}

/// One choice among a few, as a rounded rectangle: the chosen one gets a lifted fill and a check. No radio circle.
/// Put several in a `VStack(spacing: 2)`; the trailing view carries a state or a count.
public struct RadioRow<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let symbol: String?
    let selected: Bool
    let action: () -> Void
    let trailing: Trailing
    @Environment(\.corePalette) private var palette
    @Environment(\.isEnabled) private var enabled

    public init(
        _ title: String, subtitle: String? = nil, symbol: String? = nil, selected: Bool, action: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.selected = selected
        self.action = action
        self.trailing = trailing()
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s3) {
                if let symbol {
                    Image(systemName: symbol).coreFont(size: MacTextSize.title)
                        .frame(width: Space.s6, height: Space.s6).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).coreFont(size: MacTextSize.body, weight: .medium).lineLimit(1)
                    if let subtitle {
                        Text(subtitle).coreFont(size: MacTextSize.meta).foregroundStyle(palette.text2).lineLimit(1)
                    }
                }
                Spacer(minLength: Space.s2)
                trailing
                if selected {
                    Image(systemName: "checkmark").coreFont(size: MacTextSize.meta, weight: .semibold)
                        .foregroundStyle(palette.accent.ink).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Space.s3).padding(.vertical, Space.s2)
            .frame(minHeight: Space.s8 + Space.s2)
            .contentShape(coreShape(Radius.row))
        }
        .buttonStyle(
            CoreControlStyle { label, state in
                label
                    .foregroundStyle(palette.text)
                    .background(
                        selected ? GlassInk.dimHover : state.hover || state.pressed ? GlassInk.dim : .clear,
                        in: coreShape(Radius.row)
                    )
                    .coreDimWhenDisabled(enabled)
                    .corePress(state.pressed, scale: 0.985, shade: nil)
                    .animation(Motion.out(Motion.hover), value: selected)
            }
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension RadioRow where Trailing == EmptyView {
    public init(
        _ title: String, subtitle: String? = nil, symbol: String? = nil, selected: Bool, action: @escaping () -> Void
    ) {
        self.init(title, subtitle: subtitle, symbol: symbol, selected: selected, action: action) { EmptyView() }
    }
}

/// A settings row: icon and name at the left, the choices filling the rest (Terminals and Agents Defaults).
public struct SettingRow<Content: View>: View {
    let title: String
    let symbol: String
    let content: Content
    public init(_ title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }
    public var body: some View {
        HStack(spacing: Space.s3) {
            Label(title, systemImage: symbol).coreFont(size: MacTextSize.body, weight: .semibold)
                .frame(width: 96, alignment: .leading)
            content
        }
    }
}

/// A fact on one line: an icon, the name, and the value at the right (monospaced for identifiers). Without a symbol it
/// is the quiet fact of a panel's list: small type, the name in the tertiary ink, the value selectable.
public struct InfoRow<Trailing: View>: View {
    let symbol: String?
    let key: String
    let value: String
    let mono: Bool
    let trailing: Trailing
    public init(
        _ symbol: String?, _ key: String, _ value: String, mono: Bool = false, @ViewBuilder trailing: () -> Trailing
    ) {
        self.symbol = symbol
        self.key = key
        self.value = value
        self.mono = mono
        self.trailing = trailing()
    }
    public var body: some View {
        if let symbol { full(symbol) } else { quiet }
    }

    private var quiet: some View {
        HStack {
            Text(key).foregroundStyle(GlassInk.tertiary)
            Spacer(minLength: Space.s3)
            Text(value).fontWeight(.medium).foregroundStyle(GlassInk.primary).lineLimit(1).textSelection(.enabled)
            trailing
        }
        .coreFont(size: MacTextSize.detail)
        .padding(.vertical, Space.s1)
    }

    private func full(_ symbol: String) -> some View {
        HStack(spacing: Space.s3) {
            Image(systemName: symbol).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                .frame(width: 20).accessibilityHidden(true)
            Text(key).foregroundStyle(GlassInk.secondary)
            Spacer(minLength: Space.s3)
            Text(value).coreFont(size: MacTextSize.body, weight: .medium, design: mono ? .monospaced : .default)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            trailing
        }
        .coreFont(size: MacTextSize.body)
        .frame(minHeight: MacSize.controlMd)
        .accessibilityElement(children: .combine)
    }
}

extension InfoRow where Trailing == EmptyView {
    public init(_ symbol: String, _ key: String, _ value: String, mono: Bool = false) {
        self.init(symbol, key, value, mono: mono) { EmptyView() }
    }

    /// The quiet fact: no symbol.
    public init(_ key: String, _ value: String) {
        self.init(nil, key, value) { EmptyView() }
    }
}
