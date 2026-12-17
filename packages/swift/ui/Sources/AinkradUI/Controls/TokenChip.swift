import SwiftUI

/// A value in a short list the person keeps (GitHub owners, reviewers): its name and a small × that takes it out. A new
/// one rises in; Reduce Motion fades it. The toggle form is one choice of several that are each on or off (a host's
/// projects): + and the name while off, a check on the selection fill while on; a click flips it.
public struct CoreTokenChip: View {
    let text: String
    let remove: () -> Void
    /// The toggle form: whether it is on.
    let on: Bool?
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    public init(_ text: String, remove: @escaping () -> Void) {
        self.text = text
        self.remove = remove
        on = nil
    }

    /// A chip that turns on and off: `toggle` runs on a click.
    public init(_ text: String, on: Bool, toggle: @escaping () -> Void) {
        self.text = text
        self.remove = toggle
        self.on = on
    }

    public var body: some View {
        if let on { toggleChip(on) } else { removable }
    }

    private func toggleChip(_ on: Bool) -> some View {
        Button(action: remove) {
            HStack(spacing: Space.s1) {
                Image(systemName: on ? "checkmark" : "plus").coreFont(size: MacTextSize.micro, weight: .semibold)
                    .foregroundStyle(on ? GlassInk.primary : GlassInk.tertiary)
                Text(verbatim: text).coreFont(size: MacTextSize.detail, weight: .medium).lineLimit(1)
                    .foregroundStyle(on ? GlassInk.primary : GlassInk.secondary)
            }
            .padding(.horizontal, Space.s2)
            .frame(height: Space.s6)
            .background(
                on ? GlassInk.selection : hover ? GlassInk.wellHover : GlassInk.well, in: coreShape(Radius.chip)
            )
            .contentShape(coreShape(Radius.chip))
        }
        .buttonStyle(CoreQuietPressStyle())
        .onHover { hover = $0 }
        .fixedSize()
        .animation(Motion.out(Motion.hover), value: hover)
        .animation(Motion.out(Motion.hover), value: on)
        .accessibilityLabel(text)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private var removable: some View {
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
