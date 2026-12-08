import Foundation

/// Status colour family, named by role (`Palette.tone(_:)`): ok, the accent (in progress, in review), needs you, error,
/// quiet. A tone never stands alone: the label is always shown beside it.
public enum Tone: String, Sendable, Hashable, CaseIterable { case positive, accent, caution, critical, neutral }

/// Anything shown as a state: the word people read and the tone that backs it up. API states (from the API client)
/// conform to this to be drawn by `StateBadge`; the design system owns no domain states of its own.
public protocol StatusDisplay {
    var label: String { get }
    var tone: Tone { get }
}
