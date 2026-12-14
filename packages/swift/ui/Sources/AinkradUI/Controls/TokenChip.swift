import SwiftUI

/// A value in a short list the person keeps (GitHub owners, reviewers): its name and a small × that takes it out. A new
/// one rises in; Reduce Motion fades it.
public struct CoreTokenChip: View {
    let text: String
    let remove: () -> Void
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    public init(_ text: String, remove: @escaping () -> Void) {
        self.text = text
        self.remove = remove
    }

    public var body: some View {
        HStack(spacing: Space.half) {
            Text(verbatim: text).coreFont(size: MacTextSize.detail, weight: .medium).lineLimit(1)
                .foregroundStyle(GlassInk.primary)
            Button(action: remove) {
                Image(systemName: "xmark").coreFont(size: MacTextSize.micro, weight: .semibold)
                    .frame(width: Space.s5, height: Space.s5)
                    .foregroundStyle(hover ? GlassInk.primary : GlassInk.tertiary)
                    .background(hover ? GlassInk.well : .clear, in: coreShape(Space.s1))
                    .contentShape(coreShape(Space.s1))
            }
            .buttonStyle(CoreQuietPressStyle())
            .onHover { hover = $0 }
            .help("Remove \(text)")
            .accessibilityLabel("Remove \(text)")
        }
        .padding(.leading, Space.s2)
        .padding(.trailing, Space.half)
        .frame(height: Space.s6)
        .background(GlassInk.selection, in: coreShape(Radius.chip))
        .fixedSize()
        .transition(reduce ? .opacity : .opacity.combined(with: .offset(y: Space.s2)))
        .animation(Motion.out(Motion.hover), value: hover)
    }
}
