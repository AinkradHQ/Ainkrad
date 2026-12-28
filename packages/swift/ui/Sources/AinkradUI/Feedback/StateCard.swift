import SwiftUI

/// What a screen shows when it has nothing, is loading, or failed: an icon, a title, one plain line, then the actions with
/// the secondary on the left and the primary on the right. The one card for empty, error and offline states.
public struct CoreStateCard: View {
    let symbol: String
    let title: String
    let line: String
    let secondary: CoreAction?
    let primary: CoreAction?
    let framed: Bool
    @Environment(\.corePalette) private var palette
    /// `framed: false` leaves out the well, for a state that already sits inside an island (an empty list).
    public init(
        symbol: String, title: String, line: String, secondary: CoreAction? = nil, primary: CoreAction? = nil,
        framed: Bool = true
    ) {
        self.framed = framed
        self.symbol = symbol
        self.title = title
        self.line = line
        self.secondary = secondary
        self.primary = primary
    }
    public var body: some View {
        VStack(spacing: Space.s3) {
            Image(systemName: symbol).coreFont(size: MacTextSize.large, weight: .semibold)
                .foregroundStyle(palette.text2).accessibilityHidden(true)
            Text(title).coreFont(size: MacTextSize.title, weight: .semibold).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(line).foregroundStyle(palette.text2).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if secondary != nil || primary != nil {
                CoreDialogFooter(cancel: secondary, primary: primary, centered: true)
            }
        }
        .padding(Space.s5)
        .frame(maxWidth: Space.s8 * 11)
        .modifier(StateWell(framed: framed))
        .accessibilityElement(children: .contain)
    }
}

private struct StateWell: ViewModifier {
    let framed: Bool
    func body(content: Content) -> some View {
        if framed { content.coreWell() } else { content }
    }
}
