import SwiftUI

/// Tiles in as many columns as fit, each at least `minimum` wide: wallpaper and photo grids, accent swatches.
public struct CoreTileGrid<Content: View>: View {
    let minimum: CGFloat
    let spacing: CGFloat
    let content: Content

    public init(minimum: CGFloat, spacing: CGFloat = Space.s3, @ViewBuilder content: () -> Content) {
        self.minimum = minimum
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: minimum), spacing: spacing, alignment: .top)],
            alignment: .leading, spacing: Space.s3
        ) {
            content
        }
    }
}
