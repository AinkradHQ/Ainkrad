import SwiftUI

/// A glass node that answers the pointer (a map's machine, a sheet's card): it lifts 1 pt and its glass brightens on
/// hover, and gives a little on press. Reduce Motion keeps it still; the brightening stays, as a fade.
public struct CoreNodePressStyle: ButtonStyle {
    let radius: CGFloat

    public init(radius: CGFloat = Radius.pane) { self.radius = radius }

    public func makeBody(configuration: Configuration) -> some View {
        NodeBody(configuration: configuration, radius: radius)
    }

    struct NodeBody: View {
        let configuration: ButtonStyleConfiguration
        let radius: CGFloat
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var reduce

        var body: some View {
            configuration.label
                .overlay {
                    coreShape(radius).fill(GlassInk.lift(hover ? CoreHover.node : 0)).allowsHitTesting(false)
                }
                .offset(y: coreMove(reduce, hover ? -1 : 0))
                .scaleEffect(configuration.isPressed && !reduce ? 0.98 : 1)
                .onHover { hover = $0 }
                .animation(Motion.out(Motion.hover), value: hover)
                .animation(Motion.out(Motion.press), value: configuration.isPressed)
        }
    }
}

/// How much glass brightens under the pointer.
enum CoreHover {
    static let node = 0.05
    static let row = 0.04
}

extension View {
    /// The pointer over a glass row that isn't a button (a slot, a device's body): its glass brightens.
    public func coreHoverLift(radius: CGFloat = Radius.cardMac) -> some View { modifier(HoverLift(radius: radius)) }
}

private struct HoverLift: ViewModifier {
    let radius: CGFloat
    @State private var hover = false

    func body(content: Content) -> some View {
        content
            .overlay { coreShape(radius).fill(GlassInk.lift(hover ? CoreHover.row : 0)).allowsHitTesting(false) }
            .onHover { hover = $0 }
            .animation(Motion.out(Motion.hover), value: hover)
    }
}
