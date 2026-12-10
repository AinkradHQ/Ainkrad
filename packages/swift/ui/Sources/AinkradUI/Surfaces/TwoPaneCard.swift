import SwiftUI

/// A dialog card in two panes: a picture on the left, on a plain stage inset in the frame, and the content on the right.
/// For flows that explain while they ask (Setup). The frame is the one panel frame (`corePanel`).
public struct CoreTwoPaneCard<Visual: View, Content: View>: View {
    let visualWidth: CGFloat
    let minHeight: CGFloat
    let visual: Visual
    let content: Content

    public init(
        visualWidth: CGFloat = 360, minHeight: CGFloat = 470, @ViewBuilder visual: () -> Visual,
        @ViewBuilder content: () -> Content
    ) {
        self.visualWidth = visualWidth
        self.minHeight = minHeight
        self.visual = visual()
        self.content = content()
    }

    public var body: some View {
        HStack(spacing: 0) {
            visual
                .frame(width: visualWidth - Space.s2 * 2)
                .frame(maxHeight: .infinity)
                .background(GlassInk.stage, in: coreShape(Radius.cardMac))
                .padding(Space.s2)
            content
                .padding(.top, Space.s6).padding(.bottom, Space.s5)
                .padding(.leading, Space.s5).padding(.trailing, Space.s6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minHeight: minHeight)
        .fixedSize(horizontal: false, vertical: true)
        .corePanel(radius: Radius.pane, padding: 0)
    }
}
