import SwiftUI

/// A gallery screen's header (Projects, Machines): the big title with its one-line summary, then the search and the
/// main action at the right; when the window is too narrow, they move under the title.
public struct CoreGalleryHeader<Search: View, Action: View>: View {
    let title: String
    let subtitle: String
    let search: Search
    let action: Action

    /// The search field's width beside the title.
    public static var searchWidth: CGFloat { 220 }

    public init(
        _ title: String, subtitle: String, @ViewBuilder search: () -> Search, @ViewBuilder action: () -> Action
    ) {
        self.title = title
        self.subtitle = subtitle
        self.search = search()
        self.action = action()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: Space.s2) {
                heading
                Spacer(minLength: Space.s4)
                search.frame(width: Self.searchWidth)
                action
            }
            VStack(alignment: .leading, spacing: Space.s3) {
                heading
                HStack(spacing: Space.s2) {
                    search
                    action
                }
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: Space.s1 / 2) {
            Text(title).coreFont(size: MacTextSize.greeting, weight: .semibold).accessibilityAddTraits(.isHeader)
            Text(subtitle).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
        }
    }
}
