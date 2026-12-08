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
