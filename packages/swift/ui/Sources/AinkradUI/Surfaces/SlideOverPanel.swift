import SwiftUI

/// Content with a panel that slides over beside it (Hosts' quick view, Lore's Outline · Linked · History): on the right,
/// where the content narrows once to make room, or, when `compact` (a 640 window), over the content's bottom as a sheet
/// (`nested`: under the content instead, which shortens for it: a well is see-through, and covered a note's words).
/// The panel is an island; it opens and closes in one motion (`coreSlideOver`: transform and opacity, the content
/// reflowing on the same curve), and a new `id` while it is open crossfades its content in place. Reduce Motion: fades.
public struct CoreSlideOver<ID: Hashable, Content: View, Panel: View>: View {
    let id: ID?
    let compact: Bool
    let width: CGFloat
    let inset: CGFloat
    let nested: Bool
    let content: Content
    let panel: (ID) -> Panel
    @Environment(\.accessibilityReduceMotion) private var reduce

    /// `width` is the panel's beside the content; `inset` its margin from the edges it sits on (the content's gap too).
    /// `nested`: the slide-over sits inside an island already (Lore's page), so the panel is a plain well, not a second
    /// framed island (the glass frame is for outer surfaces only).
    public init(
        id: ID?, compact: Bool = false, width: CGFloat, inset: CGFloat = Space.s4, nested: Bool = false,
        @ViewBuilder content: () -> Content, @ViewBuilder panel: @escaping (ID) -> Panel
    ) {
        self.id = id
        self.nested = nested
        self.compact = compact
        self.width = width
        self.inset = inset
        self.content = content()
        self.panel = panel
    }

    public var body: some View {
        let stacked = compact && nested
        // One layout or the other, so the content keeps its identity when the window changes width.
        let layout =
            stacked
            ? AnyLayout(VStackLayout(spacing: inset)) : AnyLayout(HStackLayout(alignment: .top, spacing: inset))
        layout {
            content
            if let id, stacked {
                island(id).padding([.leading, .trailing, .bottom], inset)
                    .transition(.coreSlideOver(from: .bottom, reduce: reduce))
            } else if let id, !compact {
                island(id).frame(width: width)
                    .padding([.top, .trailing, .bottom], inset)
                    .transition(.coreSlideOver(from: .trailing, reduce: reduce))
            }
        }
        .overlay(alignment: .bottom) {
            if let id, compact, !nested {
                island(id).padding(inset).transition(.coreSlideOver(from: .bottom, reduce: reduce))
            }
        }
        .animation(Motion.calm(Motion.out(Motion.ui), reduce), value: id == nil)
    }

    /// The island stays while what it shows changes; the content crossfades in place.
    private func island(_ id: ID) -> some View {
        ZStack {
            panel(id).id(id).transition(.opacity)
        }
        .animation(Motion.calm(Motion.out(Motion.ui), reduce), value: id)
        .modifier(SlideOverSurface(nested: nested))
    }
}

/// An island on its own, a well inside one.
private struct SlideOverSurface: ViewModifier {
    let nested: Bool
    func body(content: Content) -> some View {
        if nested {
            content.clipShape(coreShape(Radius.pane)).coreWell(radius: Radius.pane)
        } else {
            content.coreIsland()
        }
    }
}
