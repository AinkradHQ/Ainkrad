import SwiftUI

/// A row's background in a list with one selection: the selection fill, gliding between rows in `glide` under `id`, or
/// the quiet well on hover. Tabs, sidebar rows and launcher rows share it, so every list selects alike. `radius`: the
/// shape it fills, for a selection that isn't a row (a host's tile on its shelf).
public struct CoreSelectionFill: View {
    let selected: Bool
    let hover: Bool
    let id: String
    let glide: Namespace.ID
    let radius: CGFloat

    public init(selected: Bool, hover: Bool = false, id: String, glide: Namespace.ID, radius: CGFloat = Radius.control)
    {
        self.radius = radius
        self.selected = selected
        self.hover = hover
        self.id = id
        self.glide = glide
    }

    public var body: some View {
        if selected {
            coreShape(radius).fill(GlassInk.selection).matchedGeometryEffect(id: id, in: glide)
        } else if hover {
            coreShape(radius).fill(GlassInk.wellHover)
        }
    }
}
