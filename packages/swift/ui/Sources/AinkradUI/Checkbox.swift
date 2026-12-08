import SwiftUI

/// A checkbox with a title and an optional plain-words detail beside it. Space toggles it; Tab reaches it.
/// States: off, on, disabled. The title can be monospaced for names like scopes.
public struct CoreCheckbox: View {
    @Environment(\.coreAccent) private var accent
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
                coreShape(4)
                    .fill(isOn ? GlassInk.accent(accent) : GlassInk.well)
                    .overlay { if !isOn { coreShape(4).strokeBorder(GlassInk.track, lineWidth: 1.5) } }
                    .overlay {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .opacity(isOn ? 1 : 0)
                    }
                    .frame(width: 16, height: 16)
                    .animation(Motion.out(Motion.hover), value: isOn)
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
