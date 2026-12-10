import SwiftUI

/// Every accent as a named swatch; the chosen one carries a check and a ring. Settings → Appearance, a project's colour.
public struct CoreAccentPicker: View {
    @Binding var selection: CoreAccent

    public init(selection: Binding<CoreAccent>) { _selection = selection }

    public var body: some View {
        CoreTileGrid(minimum: 58, spacing: Space.s2) {
            ForEach(CoreAccent.allCases, id: \.self) { accent in
                AccentTile(accent: accent, selected: selection == accent) {
                    withAnimation(Motion.out(Motion.ui)) { selection = accent }
                }
            }
        }
    }
}

/// One accent: a rounded swatch over its name.
private struct AccentTile: View {
    let accent: CoreAccent
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: Space.s2) {
                coreShape(Radius.control)
                    .fill(accent.fill)
                    .frame(width: 56, height: 32)
                    .overlay {
                        if selected { CoreSelectedCheck(accent: accent) }
                    }
                    .overlay {
                        coreShape(Radius.control)
                            .strokeBorder(GlassInk.primary.opacity(selected ? 0.6 : hover ? 0.3 : 0), lineWidth: 1.5)
                            .padding(-3)
                    }
                Text(accent.title)
                    .coreFont(size: MacTextSize.meta, weight: selected ? .semibold : .regular)
                    .foregroundStyle(selected ? GlassInk.primary : GlassInk.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .accessibilityLabel("\(accent.title) accent")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The check on a chosen tile, in `accent`'s ink; on an accent chip of its own when `chip`.
public struct CoreSelectedCheck: View {
    let accent: CoreAccent
    let chip: Bool

    public init(accent: CoreAccent, chip: Bool = false) {
        self.accent = accent
        self.chip = chip
    }

    public var body: some View {
        Image(systemName: "checkmark")
            .coreFont(size: MacTextSize.detail, weight: .semibold)
            .foregroundStyle(accent.buttonInk)
            .frame(width: chip ? Space.s6 : nil, height: chip ? Space.s6 : nil)
            .background(chip ? accent.fill : .clear, in: coreShape(Radius.chip))
            .transition(.scale.combined(with: .opacity))
            .accessibilityHidden(true)
    }
}
