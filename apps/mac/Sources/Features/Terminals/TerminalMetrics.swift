import AinkradUI
import SwiftUI

/// Terminals' tokens: sizes from the spacing scale, dims, timings and the sizes terminals open at.
enum TerminalMetrics {
    // Sizes, in points, as the approved mockup draws them (`Designs/rebuild/terminals/css/terminals.css`).
    /// A wide row's columns: name, folder chip and state words (minmax upper bounds), its age; their lower bounds.
    static let name: CGFloat = 180
    static let folder: CGFloat = 200
    static let state: CGFloat = 200
    static let age: CGFloat = 48
    static let nameMin: CGFloat = 140
    static let folderMin: CGFloat = 150
    /// A two-line row's state and age columns, under 1100.
    static let stateMedium: CGFloat = 180
    static let ageMedium: CGFloat = 40
    /// A row's height, wide and two-line.
    static let row: CGFloat = 44
    static let rowMedium: CGFloat = 52
    /// The rail (and under 1100), the empty state's little terminal, the rename field.
    static let rail: CGFloat = 288
    static let railMedium: CGFloat = 240
    static let emptyTerm: CGFloat = 320
    static let renameField: CGFloat = 280
    /// The open terminal's one-line header.
    static let header: CGFloat = 40
    /// Focus's hint pill height, a Focus toast's widest, an overlay card's widest.
    static let focusHint: CGFloat = 36
    static let focusToast: CGFloat = 360
    static let overlayCard: CGFloat = 520
    /// The smallest well whose size goes to Core.
    static let realWidth: CGFloat = 200
    static let realHeight: CGFloat = 100

    /// Settings' size line: a full-width terminal's text width at the design size, a monospaced cell's width in em.
    static let fullWidth = 1060.0
    static let cellEm = 0.6
    /// The preview's block cursor: its width and height in em.
    static let cursorWidthEm = 0.62
    static let cursorHeightEm = 1.3

    // Dims and how long things stay are AinkradUI's `Fade` and `Motion` tokens.
    // A resize waits for this much quiet; the first layout is waited for this long, looked at this often.
    static let settleTime: Duration = .milliseconds(450)
    static let layoutWait: Duration = .milliseconds(500)
    static let layoutPoll: Duration = .milliseconds(20)

    // The letterbox well: how much darker, and its stripes on a dark or a light theme.
    static let letterboxDarken = 0.4
    static let stripeOnDark = 0.035
    static let stripeOnLight = 0.05

    /// The most text a program may copy to the clipboard (OSC 52), in bytes.
    static let osc52Most = 256 * 1024

    /// The rows that rise in one after another when the list shows; the rest come with the last.
    static let riseCap = 8

    /// The size a new terminal opens at, before its screen sends its own; an AI Session panel's.
    static let openSize = (cols: 100, rows: 30)
    static let panelSize = (cols: 80, rows: 24)
}
