import SwiftUI

/// A small floating bar at the bottom of a surface (Lore's tools and panels, the mockup's `.bdock`): its controls in a
/// row on the menus' raised surface, with the island's rim and a soft shadow, as wide as its controls. The caller places
/// it (bottom centre, over the content). Fill it with `CoreIconButton`s (`selected` lights a tool that is on), plain small
/// buttons (`CoreButtonStyle(.plain, size: .small, selected:)`) and `CoreDockGap`s.
public struct CoreDock<Content: View>: View {
    let label: String
    let content: Content

    public init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    public var body: some View {
        HStack(spacing: Space.s1) { content }
            .padding(Space.s1)
            .fixedSize(horizontal: false, vertical: true)
            .coreFrame(radius: Radius.cardMac)
            .coreRim(Radius.cardMac)
            .shadow(color: GlassInk.shade(0.18), radius: Space.s3, y: Space.s2)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
    }
}

/// The space between two groups of a dock's controls (tools, then panels): a fixed gap, never a line.
public struct CoreDockGap: View {
    public init() {}
    public var body: some View { Color.clear.frame(width: Space.s3, height: 1).accessibilityHidden(true) }
}
