import SwiftUI

/// The caption above a field: meta size, semibold, secondary ink.
public struct CoreFieldLabel: View {
    let text: String
    @Environment(\.corePalette) private var palette
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text).coreFont(size: MacTextSize.meta, weight: .semibold).foregroundStyle(palette.text2)
    }
}

/// The error under a field: a warning symbol and the words, in the fail tone (never colour alone).
public struct CoreFieldError: View {
    let text: String
    @Environment(\.corePalette) private var palette
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .coreFont(size: MacTextSize.meta).foregroundStyle(palette.tone(.critical))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A field's label above it and its error below: the frame every form field shares.
struct CoreFormField<Control: View>: View {
    let label: String?
    let error: String?
    @ViewBuilder let control: Control
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            if let label { CoreFieldLabel(label) }
            control
            if let error { CoreFieldError(error) }
        }
    }
}

extension View {
    /// The one surface every form field sits on (Ahmed, 2026-11-06): a plain well at night, a light glass piece by day.
    /// Hover lightens it, focus lightens it more and lifts the edge; an error turns the edge the fail tone. No focus ring.
    /// Disabled dims it.
    public func coreFieldSurface(focused: Bool = false, error: Bool = false, radius: CGFloat = Radius.control)
        -> some View
    {
        modifier(FieldSurface(focused: focused, error: error, radius: radius))
    }
}

private struct FieldSurface: ViewModifier {
    let focused: Bool
    let error: Bool
    let radius: CGFloat
    @Environment(\.corePalette) private var palette
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        CoreControl(focused: focused) { state in
            content
                // One structure in both themes (Ahmed, 2026-11-15): the well, a stronger well on hover or focus.
                .background {
                    coreShape(radius).fill(state.focused || state.hover ? GlassInk.wellHover : GlassInk.well)
                }
                // The edge only where it says something: an error, focus, or Increase Contrast (Ahmed, 2026-11-15: no
                // outlines).
                .overlay {
                    if error || state.focused || palette.increased {
                        coreShape(radius).strokeBorder(edge, lineWidth: 1)
                    }
                }
                .coreAnimation(Motion.out(Motion.hover), value: state.focused)
        }
        .coreDimWhenDisabled(enabled)
    }

    private var edge: Color {
        if error { return palette.tone(.critical) }
        return GlassInk.primary.opacity(palette.increased ? 0.45 : 0.3)
    }
}

/// A field's placeholder, drawn by us in the secondary ink in both themes, so night and day match (Ahmed, 2026-11-15).
/// `lines: nil` lets it wrap (a text area); `inset` lines it up with text the field draws indented.
private struct FieldPlaceholder: ViewModifier {
    let text: String
    let empty: Bool
    let size: CGFloat
    let design: Font.Design
    let alignment: Alignment
    let lines: Int?
    let inset: CGFloat
    @Environment(\.corePalette) private var palette
    func body(content: Content) -> some View {
        content.overlay(alignment: alignment) {
            if empty {
                Text(text).coreFont(size: size, design: design).foregroundStyle(palette.text2).lineLimit(lines)
                    .padding(.horizontal, inset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    func coreFieldPlaceholder(
        _ text: String, empty: Bool, size: CGFloat, design: Font.Design = .default, alignment: Alignment = .leading,
        lines: Int? = 1, inset: CGFloat = 0
    ) -> some View {
        modifier(
            FieldPlaceholder(
                text: text, empty: empty, size: size, design: design, alignment: alignment, lines: lines, inset: inset))
    }
}
