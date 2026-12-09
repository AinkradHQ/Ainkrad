import Observation
import SwiftUI

extension MacTextSize {
    /// The smallest text the app draws, whatever the factor.
    public static let floor: CGFloat = 10

    /// A token size with the Text size factor applied (kept within `TextSizePrefs.range`) and the 10 pt floor. At 100 %
    /// the size is untouched; a size already under the floor (a tiny key cap) is never grown by the floor, only by a
    /// factor above 1.
    public static func scaled(_ size: CGFloat, by factor: Double) -> CGFloat {
        let f = min(max(factor, TextSizePrefs.range.lowerBound), TextSizePrefs.range.upperBound)
        if f == 1 { return size }
        return max(min(size, floor), (size * f).rounded())
    }
}

/// The Text size setting (Settings, Mac, Appearance): the one owner of the text-scale factor.
@MainActor @Observable
public final class TextSizePrefs {
    public static let shared = TextSizePrefs()
    /// The factors the app draws; `scaled(_:by:)` keeps any other value within them.
    public nonisolated static let range: ClosedRange<Double> = 0.8...2
    public var scale: Double { didSet { store.set(scale, "core.textScale") } }
    @ObservationIgnored private let store: PrefsStore

    init(defaults: UserDefaults = .standard) {
        store = PrefsStore(defaults)
        scale = store.get("core.textScale", or: 1)
    }
}

private struct CoreFontModifier: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design
    /// Outside `coreTheme()` there is none: text draws at 100 %.
    @Environment(TextSizePrefs.self) private var textSize: TextSizePrefs?
    func body(content: Content) -> some View {
        content.font(
            .system(size: MacTextSize.scaled(size, by: textSize?.scale ?? 1), weight: weight, design: design))
    }
}

extension View {
    /// The one way to set a point size: the size times the Text size setting, with the 10 pt floor.
    public func coreFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default)
        -> some View
    {
        modifier(CoreFontModifier(size: size, weight: weight, design: design))
    }
}
