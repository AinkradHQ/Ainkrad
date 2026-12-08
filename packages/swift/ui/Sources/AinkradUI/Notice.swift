import SwiftUI

/// A tone's symbol drawn in the tone's own ink, with no tile behind it. The ink of the light themes is pale, so the old
/// white glyph on an ink-coloured tile vanished (an empty white square); ink on the tinted surface always reads.
struct ToneGlyph: View {
    let symbol: String
    let ink: Color
    let size: CGFloat
    var body: some View {
        Image(systemName: symbol).coreFont(size: size * 0.5, weight: .semibold).foregroundStyle(ink)
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// The layout every banner shares (`CoreNotice`, `ConnectionBanner`, `LinkBanner`): a glyph, a bold title over its
/// detail, and an action at the trailing edge. Each banner keeps its own glyph, padding and background.
struct BannerRow<Glyph: View, Detail: View, Action: View>: View {
    let title: String
    /// The least room between the words and the action.
    let gap: CGFloat
    @ViewBuilder let glyph: Glyph
    @ViewBuilder let detail: Detail
    @ViewBuilder let action: Action

    var body: some View {
        HStack(alignment: .center, spacing: Space.s3) {
            glyph
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(title).coreFont(size: MacTextSize.headline, weight: .semibold)
                    .fixedSize(horizontal: false, vertical: true)
                detail
            }
            Spacer(minLength: gap)
            action
        }
    }
}

/// An outcome or warning in place: a symbol, a bold line, a quiet line, an optional action, tinted by tone. The words carry
/// the state; the tone backs them up. Features use this instead of each drawing their own banner.
public struct CoreNotice<Action: View>: View {
    let symbol: String
    let title: String
    let text: String
    let tone: Tone
    let action: Action
    @Environment(\.corePalette) private var palette

    public init(
        symbol: String, title: String, text: String = "", tone: Tone = .neutral, @ViewBuilder action: () -> Action
    ) {
        self.symbol = symbol
        self.title = title
        self.text = text
        self.tone = tone
        self.action = action()
    }

    public var body: some View {
        BannerRow(title: title, gap: Space.s3) {
            ToneGlyph(symbol: symbol, ink: palette.tone(tone), size: 26)
        } detail: {
            if !text.isEmpty {
                Text(text).coreFont(size: MacTextSize.body).foregroundStyle(palette.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } action: {
            action
        }
        .padding(Space.s3)
        // A plain well in both themes; the tone is on the glyph (Ahmed, 2026-11-15: same in night and day, less colour).
        .background(GlassInk.well, in: coreShape(Radius.cardMac))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text.isEmpty ? title : "\(title). \(text)")
    }
}

extension CoreNotice where Action == EmptyView {
    public init(symbol: String, title: String, text: String = "", tone: Tone = .neutral) {
        self.init(symbol: symbol, title: title, text: text, tone: tone) { EmptyView() }
    }
}

/// The panel of a dialog drawn over the shell (not a system sheet): a title and the content on a rounded glass panel.
public struct CoreDialogPanel<Content: View>: View {
    let title: String
    let symbol: String
    let hue: Hue
    let width: CGFloat
    let content: Content
    @Environment(\.corePalette) private var palette

    public init(
        _ title: String, symbol: String, hue: Hue = .accent, width: CGFloat = Space.s8 * 15,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.symbol = symbol
        self.hue = hue
        self.width = width
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            // An empty title leaves the header to the content (a sheet with its own hero).
            if !title.isEmpty { ModalHeader(title, symbol: symbol, hue: hue) }
            content
        }
        .foregroundStyle(palette.text)
        .coreFont(size: MacTextSize.body)
        .corePanel(radius: Radius.pane, padding: Space.s6)
        .frame(width: width)
        .shadow(color: GlassInk.shade(0.3), radius: 34, y: 14)
        .coreModalEntrance()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
