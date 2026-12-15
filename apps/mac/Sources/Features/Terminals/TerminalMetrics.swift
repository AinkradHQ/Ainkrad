import AinkradUI
import SwiftUI

/// Terminals' tokens: sizes from the spacing scale, dims, timings and the sizes terminals open at.
enum TerminalMetrics {
    static let name: CGFloat = Space.s8 * 5 + Space.s5
    static let folder: CGFloat = Space.s8 * 6 + Space.s2
    static let state: CGFloat = Space.s8 * 6 + Space.s2
    static let stateMedium: CGFloat = Space.s8 * 5 + Space.s5
    static let age: CGFloat = Space.s8 + Space.s4
    static let row: CGFloat = Space.s8 + Space.s3
    static let rowMedium: CGFloat = Space.s8 + Space.s5
    static let find: CGFloat = Space.s8 * 8 + Space.s1
    static let rail: CGFloat = Space.s8 * 9
    static let railMedium: CGFloat = Space.s8 * 7 + Space.s4
    /// The empty state's little terminal.
    static let emptyTerm: CGFloat = Space.s8 * 10
    /// The name and folder columns' range in a wide row (the mockup's minmax).
    static let nameMin: CGFloat = Space.s8 * 4 + Space.s3
    static let folderMin: CGFloat = Space.s8 * 4 + Space.s5 + Space.s1h

    // Dims: an offline machine's rows, the output under Reconnecting and offline, under Ended, and a split's other
    // pane; the bell's wash.
    static let offlineRow = 0.5
    static let dimCovered = 0.3
    static let dimEnded = 0.62
    static let otherPane = 0.62
    static let bellWash = 0.22

    // How long: the Focus hint, a Focus toast, a revealed edge after the pointer leaves, the Resumed note.
    static let hintTime: Duration = .seconds(2.6)
    static let toastTime: Duration = .seconds(4.2)
    static let linger: Duration = .seconds(1.5)
    static let noteTime: Duration = .seconds(2.6)
    // A resize waits for this much quiet; the first layout is waited for this long, looked at this often.
    static let settleTime: Duration = .milliseconds(450)
    static let layoutWait: Duration = .milliseconds(500)
    static let layoutPoll: Duration = .milliseconds(20)

    // The letterbox well: how much darker, and its stripes on a dark or a light theme.
    static let letterboxDarken = 0.4
    static let stripeOnDark = 0.035
    static let stripeOnLight = 0.05

    /// The rows that rise in one after another when the list shows; the rest come with the last.
    static let riseCap = 8

    /// The size a new terminal opens at, before its screen sends its own; an AI Session panel's.
    static let openSize = (cols: 100, rows: 30)
    static let panelSize = (cols: 80, rows: 24)
}
