import AinkradUI
import SwiftUI

/// Inks the mockup uses that AinkradUI does not name yet (proposed for `GlassInk`): the third text level and the amber
/// "needs you" tint behind a count.
enum ShellInk {
    static let tertiary = GlassInk.adaptive(
        .white.opacity(0.5), day: Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.5))
    static let amberFill = GlassInk.amber.opacity(0.2)
}

/// A quiet control in the shell's chrome: no fill at rest, the well on hover, the selection fill when `selected`.
/// Local until AinkradUI has a public sidebar row style (`CoreControlStyle` is internal).
struct ShellButtonStyle: ButtonStyle {
    var selected = false
    var radius: CGFloat = Radius.control
    var restFill: Color = .clear

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration, selected: selected, radius: radius, restFill: restFill)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        let selected: Bool
        let radius: CGFloat
        let restFill: Color
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var reduce

        var body: some View {
            configuration.label
                .contentShape(coreShape(radius))
                .background(
                    selected ? GlassInk.selection : hover ? GlassInk.wellHover : restFill,
                    in: coreShape(radius)
                )
                .scaleEffect(configuration.isPressed && !reduce ? 0.98 : 1)
                .animation(Motion.out(Motion.hover), value: hover)
                .animation(Motion.press(Motion.press), value: configuration.isPressed)
                .onHover { hover = $0 }
        }
    }
}

/// A sidebar item's count: plain digits, or amber on an amber tint when the person is needed. Local because
/// `CountBadge` has no quiet (unfilled) or tinted-caution form yet.
struct NavBadgeView: View {
    let badge: NavBadge
    var compact = false

    var body: some View {
        Text(badge.text)
            .coreFont(size: compact ? 10 : MacTextSize.meta, weight: .semibold)
            .monospacedDigit()
            .contentTransition(.numericText())
            .foregroundStyle(badge.needsYou ? GlassInk.amberInk : ShellInk.tertiary)
            .padding(.horizontal, compact ? Space.s1 : 6)
            .frame(minWidth: compact ? 16 : MacSize.chip, minHeight: compact ? 16 : MacSize.chip)
            .background(badge.needsYou ? ShellInk.amberFill : .clear, in: coreShape(Radius.chip))
            .fixedSize()
            .accessibilityLabel(badge.needsYou ? "\(badge.text) need you" : badge.text)
    }
}

/// The thin line under AI Sessions while sessions run: a 2 pt bar, 30 % of the track, sliding back and forth. Hidden
/// under Reduce Motion (the badge still says sessions run).
struct LiveLine: View {
    @State private var moved = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        GeometryReader { g in
            coreShape(1).fill(ShellInk.tertiary)
                .frame(width: g.size.width * 0.3)
                // grid: ok motion
                .offset(x: moved ? g.size.width : -g.size.width * 0.3)
                .animation(
                    .timingCurve(0.2, 0.8, 0.2, 1, duration: 2.2).repeatForever(autoreverses: true), value: moved
                )
                .opacity(reduce ? 0 : 1)
        }
        .frame(height: 2)
        .clipShape(coreShape(1))
        .task(id: reduce) { moved = !reduce }
        .accessibilityHidden(true)
    }
}

/// A card inside a screen: the well, a 13/600 heading with its icon, then the content and its own actions at the end.
struct ScreenCard<Content: View, Footer: View>: View {
    let title: String
    let symbol: String
    var key = ""
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Image(systemName: symbol).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                    .frame(width: Space.s4)
                Text(title).coreFont(size: MacTextSize.headline, weight: .semibold)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Space.s2)
                if !key.isEmpty {
                    Text(key).coreFont(size: MacTextSize.meta, weight: .medium).foregroundStyle(ShellInk.tertiary)
                }
            }
            .frame(height: Space.s5)
            content
            if Footer.self != EmptyView.self {
                Spacer(minLength: 0)
                HStack(spacing: Space.s2) { footer }.lineLimit(1)
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coreWell()
    }
}

extension ScreenCard where Footer == EmptyView {
    init(title: String, symbol: String, key: String = "", @ViewBuilder content: () -> Content) {
        self.init(title: title, symbol: symbol, key: key, content: content, footer: { EmptyView() })
    }
}

/// The quiet line a card shows when it has nothing yet.
struct EmptyLine: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).foregroundStyle(ShellInk.tertiary).frame(minHeight: 44, alignment: .leading)
    }
}

/// Named items as two-line rows, or the empty line when there are none (or nobody knows yet).
struct ShellItemList: View {
    let items: [ShellItem]?
    let empty: String

    var body: some View {
        if let items, !items.isEmpty {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.title).coreFont(size: MacTextSize.body, weight: .medium)
                    Text(item.detail).coreFont(size: 12).foregroundStyle(ShellInk.tertiary)
                }
                .lineLimit(1)
                .frame(minHeight: 44, alignment: .leading)
            }
        } else {
            EmptyLine(empty)
        }
    }
}
