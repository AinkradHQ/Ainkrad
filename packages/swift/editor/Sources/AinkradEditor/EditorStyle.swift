import AinkradUI
import AppKit
import SwiftUI

/// The editor's fonts, colours and spacing, from AinkradUI's inks and the mockup's `.doc` rules (`lore.css`): body 15
/// at 1.65 line height, headings 26 / 17 / 15, code 13, a 12 pt gap between blocks, 4 between list items. Every size
/// follows the body size, so Small / Medium / Large scale the whole page.
@MainActor
struct EditorStyle {
    let body: CGFloat
    /// The checkbox fill when ticked: the accent, as `CoreCheckbox` draws it.
    let accent: NSColor

    init(body: CGFloat, accent: NSColor) {
        self.body = body
        self.accent = accent
    }

    private func scaled(_ size: CGFloat) -> CGFloat { (size * body / 15).rounded() }

    // MARK: Fonts

    var bodyFont: NSFont { .systemFont(ofSize: body) }
    var boldFont: NSFont { .systemFont(ofSize: body, weight: .bold) }
    var linkFont: NSFont { .systemFont(ofSize: body, weight: .semibold) }
    var missingLinkFont: NSFont { .systemFont(ofSize: body, weight: .medium) }
    func headingFont(_ level: Int) -> NSFont {
        switch level {
        case 1: .systemFont(ofSize: scaled(26), weight: .bold)
        case 2: .systemFont(ofSize: scaled(17), weight: .semibold)
        default: .systemFont(ofSize: body, weight: .semibold)
        }
    }
    var codeFont: NSFont { .monospacedSystemFont(ofSize: scaled(13), weight: .regular) }
    /// The Markdown shown on the caret line: mono, a step smaller, quiet.
    var markerFont: NSFont { .monospacedSystemFont(ofSize: (body * 0.86).rounded(), weight: .medium) }
    var tableFont: NSFont { .systemFont(ofSize: scaled(14)) }
    var tableHeaderFont: NSFont { .systemFont(ofSize: scaled(12), weight: .semibold) }
    var captionFont: NSFont { .systemFont(ofSize: scaled(12)) }
    var langFont: NSFont { .systemFont(ofSize: scaled(11), weight: .medium) }
    /// Hidden Markdown: there, but taking no room (a zero size would fall back to the default font).
    let hiddenFont = NSFont.systemFont(ofSize: 0.01)

    // MARK: Line heights and gaps

    var lineHeight: CGFloat { (body * 1.65).rounded() }
    var codeLineHeight: CGFloat { (scaled(13) * 1.6).rounded() }
    func headingLineHeight(_ level: Int) -> CGFloat { level == 1 ? (scaled(26) * 1.25).rounded() : lineHeight }
    var blockGap: CGFloat { Space.s3 }
    var itemGap: CGFloat { Space.s1 }
    var blankHeight: CGFloat { Space.s2 }
    /// The space before a heading 2 or 3 (the mockup's 28 and 20).
    func headingGap(_ level: Int) -> CGFloat { level == 2 ? Space.s6 + Space.s1 : Space.s5 }
    /// List text's indent (the mockup's 22) and a checklist's (the 16 pt box and its 10 pt gap).
    var listIndent: CGFloat { scaled(22) }
    var taskIndent: CGFloat { checkbox + Space.s2h }
    var checkbox: CGFloat { scaled(16) }
    /// Inside a well: code and quotes (12 × 14), table rows (8 × 12).
    var wellPadV: CGFloat { Space.s3 }
    var quotePadV: CGFloat { Space.s2h }
    var wellPadH: CGFloat { Space.s3h }
    var rowPadV: CGFloat { Space.s2 }
    var rowPadH: CGFloat { Space.s3 }
    var rowGap: CGFloat { Space.half }
    var ruleHeight: CGFloat { Space.s5 }

    // MARK: Colours (dynamic: night or day by the view's appearance)

    let ink = NSColor(GlassInk.primary)
    let ink2 = NSColor(GlassInk.secondary)
    let ink3 = NSColor(GlassInk.tertiary)
    let well = NSColor(GlassInk.well)
    /// Code sits a step darker than the page, as the mockup's `--code`.
    let codeWell = NSColor(GlassInk.stage)
    let selection = NSColor(GlassInk.selection)
    let track = NSColor(GlassInk.track)
    let green = NSColor(GlassInk.green)
    let red = NSColor(GlassInk.red)
}

extension EditorStyle: @MainActor Equatable {
    /// The same look: the same text size and accent (everything else follows from them).
    static func == (a: EditorStyle, b: EditorStyle) -> Bool { a.body == b.body && a.accent == b.accent }
}
