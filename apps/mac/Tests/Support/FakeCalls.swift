import AinkradKit
import Foundation

/// What a test's fake source was asked, in order ("connect h1 m1", "save rel 14"), and the one failure it answers next:
/// the part every fake shares (Hosts, Lore).
@MainActor
final class FakeCalls {
    private(set) var asked: [String] = []
    /// The next call fails with this, once.
    var failNext: CoreError?

    /// Notes a call that can't fail.
    func record(_ words: String) { asked.append(words) }

    func call(_ words: String) throws(CoreError) {
        asked.append(words)
        if let failure = failNext {
            failNext = nil
            throw failure
        }
    }
}
