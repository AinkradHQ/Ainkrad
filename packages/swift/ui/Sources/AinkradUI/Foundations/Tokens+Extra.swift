import SwiftUI

// Tokens the Settings work added, beside the generated ones (`Tokens.swift` is written by `tokens/build.py`).

extension MacTextSize {
    /// The smallest words: chips, picture captions, badges.
    public static let micro: CGFloat = 10
    /// A count on a badge.
    public static let badge: CGFloat = 8
}

extension GlassInk {
    /// The green's quiet wash behind green words ("In use", a row that just changed).
    public static let greenWash = GlassInk.green.opacity(0.14)
    /// Ink on a green fill (a check that pops).
    public static let onGreen = Color.black.opacity(0.8)
}

extension Space {
    /// A badge's corner offset over the tile it counts on.
    public static let badgeOffset: CGFloat = 5
}

extension Motion {
    /// How long a row that just changed stays lit.
    public static let flash: Double = 1.4
    /// How long a confirmation chip ("No secrets") stays.
    public static let confirm: Double = 2.4
    /// A surface that turns into another on screen (a host's tile into its page's header).
    public static let morph: Double = 0.32
    /// The strong ease-in-out of something moving across the screen, never entering or leaving.
    public static func inOut(_ d: Double) -> Animation { .timingCurve(0.77, 0, 0.175, 1, duration: d) }
}
