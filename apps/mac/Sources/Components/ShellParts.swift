import AinkradUI
import SwiftUI

/// One thing the shell lists by name: an open question, a running AI Session or a project.
struct ShellItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    /// The quiet second line: "Harbor · claude · studio".
    let detail: String
    /// The id of a permission request that can be answered where it is listed (the bell's Deny and Allow once): the
    /// answer goes to the request that was shown. A question, a plan, a blocked or failed session and failed checks
    /// are opened instead.
    var request: String?
    var answerable: Bool { request != nil }
    /// A decision that waits for the person (a machine, an account, a model, a lesson), not a session: opening the
    /// row opens Decisions on it.
    var decision: String?
}

/// A window's content: a 13/600 heading with its icon and its own actions on the right, then the content.
struct ScreenCard<Content: View, Actions: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Image(systemName: symbol).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                    .frame(width: Space.s4)
                Text(title).coreFont(size: MacTextSize.headline, weight: .semibold)
                    .accessibilityAddTraits(.isHeader)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: Space.s2)
                HStack(spacing: Space.s2) { actions }.lineLimit(1)
            }
            .frame(minHeight: MacSize.controlMd)
            content
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

extension ScreenCard where Actions == EmptyView {
    init(title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, symbol: symbol, content: content, actions: { EmptyView() })
    }
}

/// The quiet line a card or a dropdown shows when it has nothing yet.
struct EmptyLine: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).foregroundStyle(GlassInk.tertiary).frame(
            minHeight: MacSize.controlLg + Space.s3, alignment: .leading)
    }
}

/// An item's name over its detail, one line each.
struct ItemLabel: View {
    let item: ShellItem
    /// The most lines the title takes; nil where what it says must be read whole (a request answered on the bell).
    var titleLines: Int? = 1
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(item.title).coreFont(size: MacTextSize.body, weight: .medium).lineLimit(titleLines)
                .multilineTextAlignment(.leading)
            Text(item.detail).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary).lineLimit(1)
        }
    }
}

/// Named items as two-line rows, or the empty line when there are none (or nobody knows yet).
struct ShellItemList: View {
    let items: [ShellItem]?
    let empty: String

    var body: some View {
        if let items, !items.isEmpty {
            ForEach(items) { item in
                ItemLabel(item: item).frame(minHeight: MacSize.controlLg + Space.s3, alignment: .leading)
            }
        } else {
            EmptyLine(empty)
        }
    }
}

/// The dark layer behind an overlay: a click on it closes the overlay.
struct Scrim: View {
    /// Behind a dropdown, the launcher or a palette: the screen stays readable.
    static let popup = 0.16
    /// Behind a modal (`coreModal`, "Quit Ainkrad?"): the window waits for it.
    static let modal = 0.3
    /// Behind Settings and Setup, which fill the window.
    static let deep = 0.55
    let opacity: Double
    let close: () -> Void

    var body: some View {
        Color.black.opacity(opacity)
            .contentShape(Rectangle())
            .onTapGesture(perform: close)
            .accessibilityHidden(true)
    }
}
