import SwiftUI

/// A tone's symbol drawn in the tone's own ink, with no tile behind it. The ink of the light themes is pale, so the old
/// white glyph on an ink-coloured tile vanished (an empty white square); ink on the tinted surface always reads.
struct ToneGlyph: View {
    let symbol: String
    let ink: Color
    let size: CGFloat
    /// A banner's glyph square.
    static let banner: CGFloat = 26
    var body: some View {
        Image(systemName: symbol).coreFont(size: size * 0.5, weight: .semibold).foregroundStyle(ink)
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// The one banner look (`CoreNotice`, `ConnectionBanner`, `LinkBanner`): a glyph, a bold title over its detail, and an
/// action at the trailing edge, on a plain well in both themes; the tone is on the glyph (Ahmed, 2026-11-15: same in
/// night and day, less colour; 2026-12-09: one look for every banner).
struct BannerRow<Glyph: View, Detail: View, Action: View>: View {
    let title: String
    /// Over other content (a terminal's text): the glass frame instead of the plain well, so the words read.
    var floating = false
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
            Spacer(minLength: Space.s3)
            action
        }
        .padding(Space.s3)
        .modifier(BannerBacking(floating: floating))
    }
}

private struct BannerBacking: ViewModifier {
    let floating: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if floating {
            content.coreFrame(radius: Radius.cardMac)
        } else {
            content.background(GlassInk.well, in: coreShape(Radius.cardMac))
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
    let floating: Bool
    let action: Action
    @Environment(\.corePalette) private var palette

    /// `floating`: laid over other content (a terminal's text), on the glass frame instead of the plain well.
    public init(
        symbol: String, title: String, text: String = "", tone: Tone = .neutral, floating: Bool = false,
        @ViewBuilder action: () -> Action
    ) {
        self.symbol = symbol
        self.title = title
        self.text = text
        self.tone = tone
        self.floating = floating
        self.action = action()
    }

    public var body: some View {
        BannerRow(title: title, floating: floating) {
            ToneGlyph(symbol: symbol, ink: palette.tone(tone), size: ToneGlyph.banner)
        } detail: {
            if !text.isEmpty {
                Text(text).coreFont(size: MacTextSize.body).foregroundStyle(palette.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } action: {
            action
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.spoken(title, text))
    }
}

extension CoreNotice {
    /// Title and text read as one: a title that ends its own sentence gets no second period.
    static func spoken(_ title: String, _ text: String) -> String {
        guard !text.isEmpty else { return title }
        return title.last.map { ".?!".contains($0) } == true ? "\(title) \(text)" : "\(title). \(text)"
    }
}

extension CoreNotice where Action == EmptyView {
    public init(symbol: String, title: String, text: String = "", tone: Tone = .neutral, floating: Bool = false) {
        self.init(symbol: symbol, title: title, text: text, tone: tone, floating: floating) { EmptyView() }
    }
}
