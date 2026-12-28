import SwiftUI

/// One pane: the frame and its content. No head and no footer (Ahmed, 2026-11-05): its title and actions live in its tab
/// in the top bar.
public struct CorePaneChrome<Content: View>: View {
    let title: String
    let sub: String?
    let content: Content

    public init(title: String, sub: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.sub = sub
        self.content = content()
    }

    /// The pane is the one frame holding its content on the Look's background, unless the content draws its own
    /// (`paneDrawsOwnBackground`).
    public var body: some View {
        PaneFrame {
            // Content takes exactly the pane's frame and never spills over a neighbour.
            content.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(sub.map { "\(title), \($0)" } ?? title)
    }
}

/// The pane's frame, following what its content asks for (`PaneLookKey`).
private struct PaneFrame<Content: View>: View {
    let content: Content
    @State private var ask: PaneLook = .inherit
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }
    var body: some View {
        // One structure whatever the content asks for: a branch here would rebuild the content (and tear down a
        // terminal's AppKit view) when its preference arrives.
        // The same rim as an island (the rail beside it), so both outer surfaces read alike; gone with the fill when
        // the content draws its own (Focus), by opacity so the content is never rebuilt.
        content.coreFrame(radius: Radius.pane, fill: ask != .own).coreRim(Radius.pane, shown: ask != .own)
            .onPreferenceChange(PaneLookKey.self) { ask = $0 }
    }
}

/// What a pane's content asks of the pane's background: the Look, or nothing because it draws its own (the terminal
/// screen, which carries its theme's colour).
public enum PaneLook: Equatable, Sendable {
    case inherit
    case own
}

public struct PaneLookKey: PreferenceKey {
    public static let defaultValue: PaneLook = .inherit
    public static func reduce(value: inout PaneLook, nextValue: () -> PaneLook) {
        let next = nextValue()
        if next != .inherit { value = next }
    }
}

extension View {
    /// A pane's content that draws its own background: the pane keeps its frame and drops the Look's fill.
    public func paneDrawsOwnBackground() -> some View {
        preference(key: PaneLookKey.self, value: .own)
    }
}
