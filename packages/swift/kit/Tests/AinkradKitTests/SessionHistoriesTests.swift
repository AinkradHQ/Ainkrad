import Foundation
import Testing

@testable import AinkradKit

/// Opened threads follow `session.update` events; threads nobody opened don't collect rows.
@MainActor
struct SessionHistoriesTests {
    @Test func liveRowsJoinAnOpenThreadInSeqOrderOnce() throws {
        let histories = SessionHistories()
        histories.load("ses_1", rows: [try row(1, "user", #"{"text":"Hi","attachments":[]}"#)])
        let chunk = #"{"sessionUpdate":"agent_message_chunk","messageId":"m","content":{"type":"text","text":"Hello"}}"#
        histories.apply(try update("ses_1", seq: 2, chunk))
        histories.apply(try update("ses_1", seq: 2, chunk))
        #expect(histories["ses_1"]?.items.count == 2)
        guard case .message(let message)? = histories["ses_1"]?.items.last?.content else {
            Issue.record("expected the answer")
            return
        }
        #expect(message.text == "Hello")
    }

    /// A live row that arrives before the history pages goes on top of them, and the thread folds in one pass.
    @Test func aHistoryTakesTheLiveRowsThatCameFirstWithoutRefolding() throws {
        let chunk = #"{"sessionUpdate":"agent_message_chunk","messageId":"m","content":{"type":"text","text":"w "}}"#
        let live = SessionTimeline(rows: [
            try row(5_001, "acp", chunk), try row(5_002, "user", #"{"text":"Next","attachments":[]}"#),
        ])
        var history = SessionTimeline()
        let clock = ContinuousClock()
        var shown = SessionTimeline()
        let took = try clock.measure {
            history.apply(try row(1, "user", #"{"text":"Hi","attachments":[]}"#))
            for seq in 2...5_000 {
                history.apply(try row(seq, "acp", chunk))
                // A page of 500 shows with the live rows on top.
                if seq % 500 == 0 { shown = history.adding(liveFrom: live) }
            }
        }
        #expect(took < .seconds(1))
        #expect(shown.items.count == 3)
        guard case .user("Next") = shown.items.last?.content else {
            Issue.record("the live row should come last")
            return
        }
    }

    @Test func aThreadNobodyOpenedIgnoresUpdates() throws {
        let histories = SessionHistories()
        histories.apply(try update("ses_2", seq: 1, #"{"sessionUpdate":"plan","entries":[]}"#))
        #expect(histories["ses_2"] == nil)
    }

    private func update(_ session: String, seq: Int, _ data: String) throws -> Event {
        let json =
            #"{"seq":\#(seq + 100),"at":"2026-12-04T10:00:00Z","kind":"session.update","subject":"\#(session)","data":{"seq":\#(seq),"at":"2026-12-04T10:00:00Z","kind":"acp","data":\#(data)}}"#
        return try Event(json: Data(json.utf8))
    }
}
