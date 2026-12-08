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
                .background(palette.isDay ? Color.clear : Color.white.opacity(0.05), in: coreShape(radius))
                .modifier(FrameModifier(radius: radius, fill: true))
        }
    }
}

private struct GlassModifier: ViewModifier {
    @Environment(\.corePalette) private var palette
    let radius: CGFloat
    @Environment(\.coreLook) private var look
    /// Night glass is always dark; day glass is light.
    private var scheme: ColorScheme { palette.isDay ? .light : .dark }
    func body(content: Content) -> some View {
        content.environment(\.colorScheme, scheme).background(AppSurfaceFill(look, radius: radius))
    }
}
