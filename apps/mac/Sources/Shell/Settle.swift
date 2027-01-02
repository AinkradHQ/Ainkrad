import Foundation

/// A request that takes another's place under the pointer or a key must not get the answer meant for the first:
/// input is ignored for a moment after what is under it changed.
enum Settle {
    static let time: TimeInterval = 0.5

    static func passed(since change: Date, now: Date = .now) -> Bool { now.timeIntervalSince(change) >= time }
}
