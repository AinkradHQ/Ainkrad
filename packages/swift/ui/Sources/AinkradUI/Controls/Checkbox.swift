import SwiftUI

/// A checkbox with a title and an optional plain-words detail beside it. Space toggles it; Tab reaches it.
/// States: off, on, disabled. The title can be monospaced for names like scopes.
public struct CoreCheckbox: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool
    let mono: Bool
    @Environment(\.corePalette) private var palette

    public init(_ title: String, detail: String? = nil, isOn: Binding<Bool>, mono: Bool = false) {
        self.title = title
        self.detail = detail
        self._isOn = isOn
        self.mono = mono
    }

    public var body: some View {
        // Our own box (Ahmed, 2026-11-15): the same rounded square as the scope tiles, the accent when on, in every layout
        // direction (the system checkbox lost its tick when right to left was forced).
        Button {
            isOn.toggle()
        } label: {
            HStack(alignment: .center, spacing: Space.s2) {
                CheckGlyph(on: isOn, style: .checkbox).animation(Motion.out(Motion.hover), value: isOn)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).coreFont(
                        size: MacTextSize.body, weight: .semibold, design: mono ? .monospaced : .default)
                    if let detail {
                        Text(detail).coreFont(size: MacTextSize.meta).foregroundStyle(palette.text2)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// The tick box alone, for a row that is itself the control (a repo picked in a list): the checkbox's rounded square.
public struct CoreCheckMark: View {
    let on: Bool
    public init(on: Bool) { self.on = on }
    public var body: some View { CheckGlyph(on: on, style: .checkbox).animation(Motion.out(Motion.hover), value: on) }
}

/// The tick box of a checkbox and a scope tile: a rounded square (never a circle), the accent with a white check when on.
struct CheckGlyph: View {
    enum Style {
        /// `CoreCheckbox`: 16 pt on a well.
        case checkbox
        /// `ScopeTile`: 18 pt, clear when off, a faint white edge when on.
        case tile
    }
    let on: Bool
    let style: Style
    @Environment(\.corePalette) private var palette

    var body: some View {
        let tile = style == .tile
        let shape = coreShape(tile ? Radius.chip : 4)
        shape
            .fill(on ? palette.accent.fill : tile ? .clear : GlassInk.well)
            .overlay {
                shape.strokeBorder(on ? (tile ? .white.opacity(0.25) : .clear) : GlassInk.track, lineWidth: 1.5)
            }
            .overlay {
                Image(systemName: "checkmark").coreFont(size: tile ? 11 : 10, weight: .bold).foregroundStyle(.white)
                    .opacity(on ? 1 : 0)
            }
            .frame(width: tile ? 18 : 16, height: tile ? 18 : 16)
            .accessibilityHidden(true)
    }
}

/// One permission as a tile: icon, name and what it allows. Lit in its hue when held or chosen, dim when not.
/// `upright` stacks it for a row of big choices (Add Host's ways to sign in): the icon over the name and the line, a
/// `tag` ("Recommended") at the top right, the name as written; the lit fill carries the choice.
public struct ScopeTile: View {
    let symbol: String
    let name: String
    let detail: String
    let hue: Hue
    let on: Bool
    let upright: Bool
    let tag: String?
    public init(
        symbol: String, name: String, detail: String, hue: Hue, on: Bool, upright: Bool = false, tag: String? = nil
    ) {
        self.symbol = symbol
        self.name = name
        self.detail = detail
        self.hue = hue
        self.on = on
        self.upright = upright
        self.tag = tag
    }
    public var body: some View {
        if upright { uprightBody } else { rowBody }
    }

    private var uprightBody: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(alignment: .top) {
                IconTile(symbol, hue: on ? hue : .faint, bounce: on)
                Spacer(minLength: Space.s1)
                if let tag { CoreChip(tag, compact: true) }
            }
            Text(name).coreFont(size: MacTextSize.body, weight: .semibold).fixedSize(horizontal: false, vertical: true)
            Text(detail).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(on ? GlassInk.wellHover : GlassInk.well, in: coreShape(Radius.row))
        .opacity(on ? 1 : 0.75)
        .animation(Motion.out(Motion.ui), value: on)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var rowBody: some View {
        HStack(alignment: .center, spacing: Space.s3) {
            IconTile(symbol, hue: on ? hue : .faint, bounce: on)
            VStack(alignment: .leading, spacing: 2) {
                Text(name.capitalized).coreFont(size: MacTextSize.body, weight: .semibold)
                Text(detail).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            CheckGlyph(on: on, style: .tile)
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The check carries the selection; the subject colour stays on the icon tile.
        .background(on ? GlassInk.wellHover : GlassInk.well, in: coreShape(Radius.row))
        .opacity(on ? 1 : 0.75)
        .animation(Motion.out(Motion.ui), value: on)
        .accessibilityElement(children: .combine)
        .accessibilityValue(on ? "on" : "off")
    }
}
