import SwiftUI

/// A titled glass card: icon tile, title and one line, an optional action at the top right, then the content in a soft
/// white well. Rises in when shown.
public struct GlassSection<Content: View, Accessory: View>: View {
    let title: String
    let sub: String?
    let symbol: String
    let mark: String?
    let hue: Hue
    let index: Int
    let accessory: Accessory
    let content: Content
    @State private var shown = false
    public init(
        _ title: String, sub: String? = nil, symbol: String, mark: String? = nil, hue: Hue, index: Int = 0,
        @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.sub = sub
        self.symbol = symbol
        self.mark = mark
        self.hue = hue
        self.index = index
        self.accessory = accessory()
        self.content = content()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                IconTile(symbol, hue: hue, mark: mark, bounce: shown)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).coreFont(size: MacTextSize.headline + 1, weight: .semibold)
                        .accessibilityAddTraits(.isHeader)
                    if let sub { Text(sub).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.secondary) }
                }
                Spacer(minLength: Space.s3)
                accessory
            }
            content
        }
        .foregroundStyle(GlassInk.primary)
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell()
        .coreRise(shown, index)
        .onAppear { shown = true }
    }
}

extension GlassSection where Accessory == EmptyView {
    public init(
        _ title: String, sub: String? = nil, symbol: String, mark: String? = nil, hue: Hue, index: Int = 0,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title, sub: sub, symbol: symbol, mark: mark, hue: hue, index: index, accessory: { EmptyView() },
            content: content)
    }
}

/// A section's action: an icon and a word, the icon bouncing once when the pointer arrives.
public struct SectionAction: View {
    let title: String
    let symbol: String
    let danger: Bool
    let action: () -> Void
    public init(_ title: String, symbol: String, danger: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.danger = danger
        self.action = action
    }
    public var body: some View {
        CoreControl { state in
            Button(action: action) {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: symbol).coreEnterBounce(state.hover)
                }
            }
            .buttonStyle(CoreButtonStyle(danger ? .danger : .secondary))
        }
    }
}
