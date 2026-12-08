import SwiftUI

/// One accent as a rounded swatch with its name; the chosen one carries a check. Settings › Appearance › Accent, and the
/// project colour in Projects.
public struct AccentTile: View {
    let accent: CoreAccent
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    public init(accent: CoreAccent, selected: Bool, action: @escaping () -> Void) {
        self.accent = accent
        self.selected = selected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            VStack(spacing: Space.s2) {
                coreShape(Radius.control).fill(accent.fill)
                    .frame(width: 56, height: 32)
                    .overlay {
                        if selected {
                            Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .overlay {
                        coreShape(Radius.control).strokeBorder(
                            GlassInk.primary.opacity(selected ? 0.6 : hovering ? 0.3 : 0), lineWidth: 1.5
                        ).padding(-3)
                    }
                Text(accent.title).coreFont(size: MacTextSize.meta, weight: selected ? .semibold : .regular)
                    .foregroundStyle(selected ? GlassInk.primary : GlassInk.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(accent.title) accent")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Every accent as named swatches in one wrapping grid.
public struct AccentPicker: View {
    @Binding var selection: CoreAccent
    public init(selection: Binding<CoreAccent>) { _selection = selection }
    public var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 64), spacing: Space.s3, alignment: .top)],
            alignment: .leading, spacing: Space.s3
        ) {
            ForEach(CoreAccent.allCases, id: \.self) { a in
                AccentTile(accent: a, selected: selection == a) {
                    withAnimation(Motion.out(Motion.ui)) { selection = a }
                }
            }
        }
    }
}
