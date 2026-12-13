import SwiftUI

/// One language's part of the code: a name and its share, 0 to 1.
public struct LanguageShare: Hashable, Sendable {
    public let name: String
    public let share: Double
    public init(_ name: String, _ share: Double) {
        self.name = name
        self.share = share
    }
}

/// What a project is written in (Ahmed, 2026-12-12, the Projects mockup): a thin bar of rounded segments, one per
/// language and as wide as its share, over a caption that says it in words ("Go 41% · TypeScript 39%"). The colours are
/// calm on purpose, so the caption carries the meaning. No languages reads "No code yet".
public struct LanguageBar: View {
    let languages: [LanguageShare]
    @Environment(\.corePalette) private var palette

    /// Shows the first four; the shares need not add up to 1.
    public init(_ languages: [LanguageShare]) {
        self.languages = Array(languages.filter { $0.share > 0 }.prefix(Bar.most))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Bar.gap) {
            GeometryReader { geo in
                HStack(spacing: Bar.segmentGap) {
                    if languages.isEmpty {
                        coreShape(Bar.radius).fill(GlassInk.track)
                    }
                    ForEach(languages, id: \.name) { lang in
                        coreShape(Bar.radius).fill(Self.colour(lang.name))
                            .frame(width: max(Bar.minimum, width(lang, in: geo.size.width)))
                    }
                }
            }
            .frame(height: Bar.height)
            Text(Self.caption(languages)).coreFont(size: MacTextSize.meta).monospacedDigit()
                .foregroundStyle(GlassInk.tertiary).lineLimit(1).truncationMode(.tail)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.caption(languages))
    }

    private func width(_ lang: LanguageShare, in total: CGFloat) -> CGFloat {
        let sum = languages.reduce(0) { $0 + $1.share }
        let room = total - Bar.segmentGap * CGFloat(max(languages.count - 1, 0))
        return room * CGFloat(lang.share / max(sum, .ulpOfOne))
    }

    /// "Go 41% · TypeScript 39% · CSS 11%", or "No code yet".
    public static func caption(_ languages: [LanguageShare]) -> String {
        guard !languages.isEmpty else { return String(localized: "No code yet", bundle: .module) }
        return languages.map { "\($0.name) \(Int(($0.share * 100).rounded()))%" }.joined(separator: " · ")
    }

    /// The mockup's calm language colours (desaturated: no neon, no gold); any other language gets a quiet slate.
    public static func colour(_ name: String) -> Color {
        Bar.colours[name].map { Color(hex: $0) } ?? GlassInk.slate
    }
}

private enum Bar {
    static let most = 4
    static let height: CGFloat = 6
    static let radius: CGFloat = 2
    static let segmentGap: CGFloat = 2
    static let minimum: CGFloat = 3
    static let gap: CGFloat = 5
    static let colours: [String: UInt32] = [
        "TypeScript": 0x6F8FC9, "JavaScript": 0x8FA0C9, "Go": 0x6FB3B8, "CSS": 0x9C8FC4, "PHP": 0x8A8FB8,
        "Rust": 0xA88C86, "Shell": 0x8FA39A, "Swift": 0xA9908E, "Python": 0x7FA2B8, "HTML": 0xB59A8A,
        "Kotlin": 0xA08BC0, "Ruby": 0xB08A92, "Java": 0x9C9A82,
    ]
}

/// Commits per week as small rounded bars, the last four (this month) in fuller ink, over a caption ("55 commits this
/// month"). The bars scale to the series' own week with the most; no weeks draws a flat quiet track.
public struct Sparkline: View {
    let weekly: [Int]
    let caption: String

    /// `weekly`: oldest first; the last twelve are drawn.
    public init(weekly: [Int], caption: String) {
        self.weekly = Array(weekly.suffix(Spark.weeks))
        self.caption = caption
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: Spark.gap) {
            HStack(alignment: .bottom, spacing: Spark.barGap) {
                let top = max(weekly.max() ?? 0, 1)
                ForEach(Array(weekly.enumerated()), id: \.offset) { i, count in
                    coreShape(Spark.radius)
                        .fill(i >= weekly.count - Spark.recent ? GlassInk.secondary : GlassInk.tertiary.opacity(0.55))
                        .frame(
                            width: Spark.barWidth,
                            height: Spark.floor + (Spark.height - Spark.floor) * CGFloat(count) / CGFloat(top))
                }
            }
            .frame(height: Spark.height, alignment: .bottom)
            Text(caption).coreFont(size: MacTextSize.meta).monospacedDigit().foregroundStyle(GlassInk.tertiary)
                .lineLimit(1)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
        .help(String(localized: "Commits per week, last 12 weeks", bundle: .module))
    }
}

private enum Spark {
    static let weeks = 12
    static let recent = 4
    static let height: CGFloat = 18
    static let floor: CGFloat = 2
    static let barWidth: CGFloat = 4
    static let barGap: CGFloat = 2
    static let radius: CGFloat = 1.5
    static let gap: CGFloat = 3
}
