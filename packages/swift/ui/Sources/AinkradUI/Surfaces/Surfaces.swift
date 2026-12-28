import SwiftUI

extension View {
    /// A control's surface: the Look's content background (solid under Reduce Transparency), drawn in the night or day
    /// colour scheme of the palette. Not Liquid Glass (Ahmed, 2026-11-15). Never put it on a `corePanel`.
    public func coreGlass(radius: CGFloat = Radius.control) -> some View {
        modifier(GlassModifier(radius: radius))
    }

    /// The content surface of dialogs, sheets and pop-ups: the one frame (see `coreFrame`).
    public func corePanel(radius: CGFloat = Radius.pane, padding: CGFloat = Space.s4) -> some View {
        modifier(PanelModifier(radius: radius, padding: padding))
    }
}

private struct PanelModifier: ViewModifier {
    @Environment(\.coreSolidOnly) private var solid
    @Environment(\.corePalette) private var palette
    let radius: CGFloat
    let padding: CGFloat
    /// Every panel, dialog, sheet and pop-up is the one frame (Ahmed, 2026-11-06), holding the content on the Look's
    /// background (Settings, Appearance). Reduce Transparency keeps a solid panel.
    func body(content: Content) -> some View {
        if solid {
            content.padding(padding).background(palette.panelStrong, in: coreShape(radius))
        } else {
            // Night: a faint lift so the panel reads as a lighter surface over dark pages, whatever the Look.
            content.padding(padding)
                .background(palette.theme == .day ? Color.clear : Color.white.opacity(0.05), in: coreShape(radius))
                .modifier(FrameModifier(radius: radius, fill: true))
        }
    }
}

private struct GlassModifier: ViewModifier {
    @Environment(\.corePalette) private var palette
    let radius: CGFloat
    @Environment(\.coreLook) private var look
    func body(content: Content) -> some View {
        content.environment(\.colorScheme, palette.colorScheme).background(AppSurfaceFill(look, radius: radius))
    }
}

extension View {
    /// A row that scrolls sideways and is cut at its trailing edge (a filter strip wider than its window) fades out
    /// there instead, so it reads as "more this way". `cut` says whether it is cut now; when it isn't, nothing is
    /// masked at all. The fade spans `Space.s8`; the mask reaches `Space.s4` past the other edges, so a shadow there
    /// stays whole.
    public func coreTrailingFade(_ cut: Bool) -> some View { modifier(TrailingFade(cut: cut)) }
}

private struct TrailingFade: ViewModifier {
    let cut: Bool

    func body(content: Content) -> some View {
        if cut {
            content.mask {
                GeometryReader { box in
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 1 - Space.s8 / max(box.size.width, 1)),
                            .init(color: .clear, location: 1),
                        ], startPoint: .leading, endPoint: .trailing)
                }
                .padding([.leading, .vertical], -Space.s4)
            }
        } else {
            content
        }
    }
}
