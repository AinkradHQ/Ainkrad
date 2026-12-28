import SwiftUI

/// A quiet control in chrome (a bar icon, a tab's close button, a tile): no fill at rest, the well on hover, the
/// selection fill when `selected`. It presses in slightly; Reduce Motion keeps it still.
public struct CoreQuietButtonStyle: ButtonStyle {
    let selected: Bool
    let radius: CGFloat

    public init(selected: Bool = false, radius: CGFloat = Radius.control) {
        self.selected = selected
        self.radius = radius
    }

    public func makeBody(configuration: Configuration) -> some View {
        QuietBody(configuration: configuration, selected: selected, radius: radius)
    }
}

private struct QuietBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    let radius: CGFloat
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.coreForcedInteraction) private var forced

    var body: some View {
        let hover = hover || forced == .hover
        return configuration.label
            .contentShape(coreShape(radius))
            .background(selected ? GlassInk.selection : hover ? GlassInk.wellHover : .clear, in: coreShape(radius))
            .scaleEffect(configuration.isPressed && !reduce ? 0.98 : 1)
            .animation(Motion.out(Motion.hover), value: hover)
            .animation(Motion.press(Motion.press), value: configuration.isPressed)
            .onHover { self.hover = $0 }
    }
}
