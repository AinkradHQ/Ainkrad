import SwiftUI

/// One island of a page (Projects' and a host's, the mockups' `.isl`): the island surface with its title, an optional
/// count and line, and actions on the right. Filling a fixed height (three columns), its content scrolls on its own.
/// `symbol` puts a quiet glyph before the title (a host's cards); none by default.
public struct CoreIsland<Accessory: View, Content: View>: View {
    let title: String
    let symbol: String?
    let count: Int?
    let subtitle: String?
    let fill: Bool
    let accessory: Accessory
    let content: Content

    public init(
        _ title: String, symbol: String? = nil, count: Int? = nil, subtitle: String? = nil, fill: Bool,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.symbol = symbol
        self.count = count
        self.subtitle = subtitle
        self.fill = fill
        self.accessory = accessory()
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                if let symbol {
                    Image(systemName: symbol).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                        .accessibilityHidden(true)
                }
                Text(title).coreFont(size: MacTextSize.headline, weight: .semibold).foregroundStyle(GlassInk.primary)
                    .lineLimit(1).accessibilityAddTraits(.isHeader)
                if let count { CountBadge(count, tone: .neutral, showsZero: true) }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary).lineLimit(1)
                }
                Spacer(minLength: Space.s2)
                accessory
            }
            .frame(minHeight: MacSize.controlMd)
            if fill {
                // The list fades at the island's bottom edge, so one taller than the island reads as "more below"
                // (scroll bars show only while scrolling). The padding keeps a list that fits, and the last row of a
                // scrolled one, clear of the fade.
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) { content }.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, Space.s4)
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: .infinity)
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: Space.s4)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 0) { content }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .topLeading)
        .coreIsland()
    }
}

extension CoreIsland where Accessory == EmptyView {
    /// An island with nothing at the right of its title.
    public init(
        _ title: String, symbol: String? = nil, count: Int? = nil, subtitle: String? = nil, fill: Bool,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title, symbol: symbol, count: count, subtitle: subtitle, fill: fill, accessory: { EmptyView() },
            content: content)
    }
}

/// A quiet sentence in an island: an empty or loading state.
public struct CoreIslandNote: View {
    let text: String
    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Space.s2)
            .padding(.vertical, Space.s2)
    }
}

extension View {
    /// The island, matched by `id` in `namespace` so one surface morphs into another (a host's tile into its page's
    /// header). No namespace (Reduce Motion): the plain island, and the two crossfade.
    public func coreIsland(matching id: String, in namespace: Namespace.ID?) -> some View {
        modifier(MatchedIsland(id: id, namespace: namespace))
    }
}

private struct MatchedIsland: ViewModifier {
    let id: String
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let namespace {
            content.coreIsland().matchedGeometryEffect(id: id, in: namespace)
        } else {
            content.coreIsland()
        }
    }
}
