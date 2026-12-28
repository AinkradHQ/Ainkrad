import SwiftUI

/// Tiles in as many columns as fit, each at least `minimum` wide: wallpaper and photo grids, accent swatches.
/// `columns` fixes the count instead (the caller works it out from the width the grid ends at), so a width that eases
/// to a new value moves the tiles once, to their final rows, instead of reflowing them on the way.
public struct CoreTileGrid<Content: View>: View {
    let minimum: CGFloat
    let spacing: CGFloat
    let columns: Int?
    let content: Content

    public init(
        minimum: CGFloat, spacing: CGFloat = Space.s3, columns: Int? = nil, @ViewBuilder content: () -> Content
    ) {
        self.minimum = minimum
        self.spacing = spacing
        self.columns = columns
        self.content = content()
    }

    private var items: [GridItem] {
        guard let columns else { return [GridItem(.adaptive(minimum: minimum), spacing: spacing, alignment: .top)] }
        // No minimum here: a set count only shares out the width it's given, so a count that's one too many makes the
        // tiles a little narrower instead of pushing the grid (and the page around it) past its edge.
        return Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: columns)
    }

    public var body: some View {
        LazyVGrid(
            columns: items,
            alignment: .leading, spacing: Space.s3
        ) {
            content
        }
    }
}

/// How many `CoreTileGrid` tiles of at least `minimum` fit in `width`, `spacing` apart; at least one.
public func coreTileColumns(fitting width: CGFloat, minimum: CGFloat, spacing: CGFloat = Space.s3) -> Int {
    max(1, Int((width + spacing) / (minimum + spacing)))
}
