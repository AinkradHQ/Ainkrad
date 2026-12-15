import AinkradUI
import SwiftUI

/// Settings → Apps → Terminals: the theme inside every terminal, its font and size, the cursor, how a terminal opens,
/// and End and the bell (the mockup's `settingsHTML`). Every open terminal follows a change at once.
struct TerminalsSettings: View {
    @AppStorage(Prefs.terminalTheme) private var theme: TerminalTheme
    @AppStorage(Prefs.terminalFont) private var font: TerminalFont
    @AppStorage(Prefs.terminalSize) private var size: Int
    @AppStorage(Prefs.terminalCursor) private var cursor: CursorShape
    @AppStorage(Prefs.terminalBlink) private var blink: Bool
    @AppStorage(Prefs.startInFocus) private var startInFocus: Bool
    @AppStorage(Prefs.hideRailOnOpen) private var hideRail: Bool
    @AppStorage(Prefs.confirmEnd) private var confirmEnd: Bool
    @AppStorage(Prefs.terminalBell) private var bell: Bool

    private var style: TerminalStyle { TerminalStyle(theme: theme, font: font, size: size, cursor: cursor) }

    var body: some View {
        VStack(spacing: Space.s4) {
            GlassSection(
                "Theme", sub: "Colours inside every terminal. The window stays glass.",
                symbol: "circle.lefthalf.filled",
                hue: .accent, index: 0
            ) {
                CorePreviewSplit {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: Space.s2), GridItem(.flexible())], spacing: Space.s2
                    ) {
                        ForEach(TerminalTheme.allCases, id: \.self) { option in
                            ThemeTile(theme: option, font: font, selected: theme == option) { theme = option }
                        }
                    }
                } preview: {
                    MiniTerminal(style: style)
                }
            }
            GlassSection(
                "Text", sub: "The font and size of terminal text", symbol: Route.terminals.symbol, hue: .accent,
                index: 1
            ) {
                VStack(spacing: 0) {
                    CoreSettingLine("Font") {
                        CoreSegmented(
                            "Font", segments: TerminalFont.allCases.map { CoreSegment($0, $0.title) }, selection: $font,
                            small: true)
                    }
                    CoreSettingLine(
                        "Size", sub: "\(size) pt fits about \(Self.columns(size)) columns in a full-width terminal"
                    ) {
                        CoreNumberStepper(value: $size, in: Prefs.terminalSizes, noun: "point text")
                    }
                }
            }
            GlassSection(
                "Cursor", sub: "How the cursor looks where you type", symbol: "character.cursor.ibeam", hue: .accent,
                index: 2
            ) {
                VStack(spacing: 0) {
                    CoreSettingLine("Style") {
                        CoreSegmented(
                            "Cursor style", segments: CursorShape.allCases.map { CoreSegment($0, $0.title) },
                            selection: $cursor, small: true)
                    }
                    SwitchLine(title: "Blink", sub: "Reduce Motion keeps it still", isOn: $blink)
                }
            }
            GlassSection(
                "Opening a terminal", sub: "How much is around a terminal when it opens",
                symbol: "arrow.up.left.and.arrow.down.right", hue: .accent, index: 3
            ) {
                VStack(spacing: 0) {
                    SwitchLine(
                        title: "Start terminals in Focus", sub: "Only the terminal, edge to edge. ⇧⌘F or Esc leaves.",
                        isOn: $startInFocus)
                    SwitchLine(
                        title: "Hide the rail when a terminal opens", sub: "The list of terminals stays one ⌃⌘S away",
                        isOn: $hideRail)
                }
            }
            GlassSection(
                "Ending", sub: "What happens when a terminal ends or rings", symbol: "exclamationmark.triangle",
                hue: .accent, index: 4
            ) {
                VStack(spacing: 0) {
                    SwitchLine(
                        title: "Confirm before End", sub: "Asks before it stops what is running", isOn: $confirmEnd)
                    SwitchLine(
                        title: "Notify when a bell rings", sub: "A banner when a terminal you are not looking at rings",
                        isOn: $bell)
                }
            }
        }
    }

    /// About how many columns a full-width terminal fits at `size` points.
    static func columns(_ size: Int) -> Int {
        Int((TerminalMetrics.fullWidth / (Double(size) * TerminalMetrics.cellEm)).rounded())
    }
}

/// One palette: its strip of sample words and its name.
private struct ThemeTile: View {
    let theme: TerminalTheme
    let font: TerminalFont
    let selected: Bool
    let pick: () -> Void

    var body: some View {
        let c = theme.colors
        Button(action: pick) {
            VStack(alignment: .leading, spacing: Space.s2) {
                HStack(spacing: Space.s1h) {
                    Text("❯").foregroundStyle(TerminalColors.color(c.green))
                    Text("ls").foregroundStyle(TerminalColors.color(c.blue))
                    Text("src").foregroundStyle(TerminalColors.color(c.yellow))
                    Text("err").foregroundStyle(TerminalColors.color(c.red))
                }
                .font(font.swiftUI(MacTextSize.detail))
                .padding(.horizontal, Space.s2h)
                .frame(maxWidth: .infinity, minHeight: MacSize.controlLg, alignment: .leading)
                .background(TerminalColors.color(c.background), in: coreShape(Radius.chip))
                Text(theme.title).coreFont(size: MacTextSize.detail, weight: selected ? .semibold : .medium)
                    .foregroundStyle(selected ? GlassInk.primary : GlassInk.secondary)
            }
            .padding(Space.s2)
            .background(selected ? GlassInk.selection : GlassInk.well, in: coreShape(Radius.control))
            .overlay {
                coreShape(Radius.control).strokeBorder(GlassInk.secondary, lineWidth: Space.half).opacity(
                    selected ? 1 : 0)
            }
        }
        .buttonStyle(CoreQuietPressStyle())
        .accessibilityLabel("\(theme.title) theme")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A small terminal drawn in the chosen style: the theme's preview.
private struct MiniTerminal: View {
    let style: TerminalStyle

    var body: some View {
        let c = style.colors
        let size = CGFloat(max(Prefs.terminalSizes.lowerBound, style.size - 2))
        VStack(alignment: .leading, spacing: Space.half) {
            line(("~ ", c.blue), ("❯ ", c.green), ("npm test", c.text))
            line((" ✓ ", c.green), ("total.test.ts", c.text))
            line((" ✗ ", c.red), ("summary.test.tsx", c.text))
            line(("Tests ", c.dim), ("53 passed ", c.green), ("1 failed", c.red))
            HStack(spacing: 0) {
                line(("~ ", c.blue), ("❯ ", c.green))
                cursor(c.cursor, size: size)
            }
        }
        .font(style.font.swiftUI(size))
        .padding(Space.s2h)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TerminalColors.color(c.background), in: coreShape(Radius.control))
        .accessibilityHidden(true)
    }

    private func line(_ parts: (String, UInt32)...) -> some View {
        parts.reduce(Text("")) { text, part in
            Text("\(text)\(Text(part.0).foregroundStyle(TerminalColors.color(part.1)))")
        }
        .lineLimit(1)
    }

    @ViewBuilder private func cursor(_ hex: UInt32, size: CGFloat) -> some View {
        let color = TerminalColors.color(hex)
        switch style.cursor {
        case .block:
            color.frame(width: size * TerminalMetrics.cursorWidthEm, height: size * TerminalMetrics.cursorHeightEm)
        case .bar: color.frame(width: Space.half, height: size * TerminalMetrics.cursorHeightEm)
        case .underline:
            color.frame(width: size * TerminalMetrics.cursorWidthEm, height: Space.half)
                .frame(height: size * TerminalMetrics.cursorHeightEm, alignment: .bottom)
        }
    }
}
