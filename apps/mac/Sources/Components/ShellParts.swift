import AinkradUI
import SwiftUI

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
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(item.title).coreFont(size: MacTextSize.body, weight: .medium)
            Text(item.detail).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
        }
        .lineLimit(1)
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

/// A state's small square in its colour. A live state breathes (`breathe`: seconds per breath); a change of `state`
/// pops it once.
struct StatusDot: View {
    let color: Color
    var size: CGFloat = Space.s2
    var breathe: Double?
    var state = ""
    @State private var low = false

    var body: some View {
        coreShape(2).fill(color).frame(width: size, height: size)
            .opacity(low ? 0.3 : 1)
            .keyframeAnimator(initialValue: 1.0, trigger: state) { dot, scale in
                dot.scaleEffect(scale)
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(1.6, duration: 0.16)
                    CubicKeyframe(1, duration: 0.24)
                }
            }
            .task(id: breathe) {
                low = false
                guard let breathe else { return }
                while !Task.isCancelled {
                    withAnimation(.easeInOut(duration: breathe / 2)) { low.toggle() }
                    try? await Task.sleep(for: .seconds(breathe / 2))
                }
            }
            .accessibilityHidden(true)
    }
}

/// The dark layer behind an overlay: a click on it closes the overlay. Deeper for Settings, light for the launcher.
struct Scrim: View {
    let opacity: Double
    let close: () -> Void

    var body: some View {
        Color.black.opacity(opacity)
            .contentShape(Rectangle())
            .onTapGesture(perform: close)
            .accessibilityHidden(true)
    }
}
