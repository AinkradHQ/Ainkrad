import SwiftUI

/// A row's background in a list with one selection: the selection fill, gliding between rows in `glide` under `id`, or
/// the quiet well on hover. Tabs, sidebar rows and launcher rows share it, so every list selects alike.
public struct CoreSelectionFill: View {
    let selected: Bool
    let hover: Bool
    let id: String
    let glide: Namespace.ID

    public init(selected: Bool, hover: Bool = false, id: String, glide: Namespace.ID) {
        self.selected = selected
        self.hover = hover
        self.id = id
        self.glide = glide
    }

    public var body: some View {
        if selected {
            coreShape(Radius.control).fill(GlassInk.selection).matchedGeometryEffect(id: id, in: glide)
        } else if hover {
            coreShape(Radius.control).fill(GlassInk.wellHover)
        }
    }
}
