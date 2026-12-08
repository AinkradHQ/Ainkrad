import Testing

@testable import AinkradUI

@MainActor
struct FeedbackTests {
    @Test func onlyUndoTakesCommandZ() {
        let undo = ToastItem("Closed", action: .undo {})
        let retry = ToastItem("Failed", kind: .error, action: .custom("Retry") {})
        #expect(undo.action?.undoes == true && undo.action?.title == "Undo")
        #expect(retry.action?.undoes == false && retry.action?.title == "Retry")
        #expect(ToastItem("Saved").lifetime < undo.lifetime)
    }

    @Test func settledAnnouncementsCollapse() throws {
        // A second post on one channel inside the delay cancels the first: a link that flaps is read once.
        let channel = "test-\(#function)"
        CoreAnnounce.settled(channel, "one", after: .seconds(60))
        let first = try #require(CoreAnnounce.pending[channel])
        CoreAnnounce.settled(channel, "two", after: .seconds(60))
        let second = try #require(CoreAnnounce.pending[channel])
        #expect(first.isCancelled && !second.isCancelled)
        second.cancel()
    }
}
