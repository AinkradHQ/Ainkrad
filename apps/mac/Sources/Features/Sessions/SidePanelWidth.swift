import AinkradUI
import CoreGraphics

/// How wide the side panel is beside the conversation, and what gives way for it.
enum SidePanelWidth {
    /// The panel never takes more than half of what it shares with the conversation; when that half is narrower than
    /// this, it takes the conversation's place.
    static let narrowest: CGFloat = 320

    /// Its width beside the conversation in a tile this wide, or nil when it takes the tile's place. Before the tile is
    /// measured (0), as wanted.
    static func beside(tile: CGFloat, wanted: CGFloat) -> CGFloat? {
        guard tile > 0 else { return wanted }
        return tile / 2 < narrowest ? nil : min(wanted, tile / 2)
    }

    /// The narrowest AI Sessions window that keeps the session list beside the conversation. The list gives way
    /// before the panel does: with the panel open, what is left beside the list (inside the island's padding) must
    /// still hold the conversation and the panel, so a wider window never takes away what a narrower one showed.
    @MainActor static func listNeeds(panelOpen: Bool) -> CGFloat {
        SessionsSidebar.width + (panelOpen ? 2 * narrowest + 2 * Space.s3 : SessionsScreen.conversationBeside)
    }

    /// The width the conversation and the panel share in a window this wide: inside the island's padding, less the
    /// list where it shows. Worked out from the window's width alone, so it is right on the first pass.
    @MainActor static func row(window: CGFloat, panelOpen: Bool, listHidden: Bool) -> CGFloat {
        let list = !listHidden && window >= listNeeds(panelOpen: panelOpen)
        return window - (list ? SessionsSidebar.width : 0) - 2 * Space.s3
    }
}
