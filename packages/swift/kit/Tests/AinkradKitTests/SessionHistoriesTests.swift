import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing
import os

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
        // Live rows wait for one change together, a frame later.
        #expect(histories["ses_1"]?.items.count == 1)
        histories.flush()
        #expect(histories["ses_1"]?.items.count == 2)
        guard case .message(let message)? = histories["ses_1"]?.items.last?.content else {
            Issue.record("expected the answer")
            return
        }
        #expect(message.text == "Hello")
    }

    /// Live rows that arrive while the history loads stay on top of each page, and the page that holds one of them
    /// shows it once.
    @Test func openingKeepsTheLiveRowsThatCameWhileItLoaded() async throws {
        let histories = SessionHistories()
        let chunk = { (text: String) in
            #"{"sessionUpdate":"agent_message_chunk","messageId":"m","content":{"type":"text","text":"\#(text)"}}"#
        }
        let user = { (seq: Int, text: String) in
            #"{"seq":\#(seq),"at":"2026-12-04T14:24:00Z","kind":"user","data":{"text":"\#(text)","attachments":[]}}"#
        }
        let acp = { (seq: Int, text: String) in
            #"{"seq":\#(seq),"at":"2026-12-04T14:24:00Z","kind":"acp","data":\#(chunk(text))}"#
        }
        let pages = [
            #"{"updates":[\#(user(1, "Hi")),\#(acp(2, "a "))],"next":2}"#,
            #"{"updates":[\#(acp(3, "b ")),\#(user(4, "More"))],"next":null}"#,
        ]
        // Seq 3 is also in the second page; seq 5 comes after the whole history.
        let early = [
            try update("ses_1", seq: 3, chunk("b ")),
            try update("ses_1", seq: 5, #"{"text":"Next","attachments":[]}"#, kind: "user"),
        ]
        let transport = PagedTransport(pages) { page in
            await MainActor.run {
                if page == 0 {
                    for event in early { histories.apply(event) }
                } else {
                    #expect(texts(histories["ses_1"]) == ["Hi", "a b ", "Next"])
                }
            }
        }
        try await histories.open("ses_1", using: connection(transport))
        #expect(texts(histories["ses_1"]) == ["Hi", "a b ", "More", "Next"])
        #expect(histories.loaded.contains("ses_1"))
    }

    @Test func aThreadNobodyOpenedIgnoresUpdates() throws {
        let histories = SessionHistories()
        histories.apply(try update("ses_2", seq: 1, #"{"sessionUpdate":"plan","entries":[]}"#))
        histories.flush()
        #expect(histories["ses_2"] == nil)
    }

    @Test func liveRowsJoinTheirThreadOnTheirOwn() async throws {
        let histories = SessionHistories()
        histories.load("ses_1", rows: [])
        histories.apply(try update("ses_1", seq: 1, #"{"text":"Hi","attachments":[]}"#, kind: "user"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(histories["ses_1"]?.items.count == 1)
    }

    private func update(_ session: String, seq: Int, _ data: String, kind: String = "acp") throws -> Event {
        let json =
            #"{"seq":\#(seq + 100),"at":"2026-12-04T10:00:00Z","kind":"session.update","subject":"\#(session)","data":{"seq":\#(seq),"at":"2026-12-04T10:00:00Z","kind":"\#(kind)","data":\#(data)}}"#
        return try Event(json: Data(json.utf8))
    }
}

/// Each item's text: what you wrote, or the answer.
private func texts(_ timeline: SessionTimeline?) -> [String] {
    (timeline?.items ?? []).compactMap {
        switch $0.content {
        case .user(let text): text
        case .message(let message): message.text
        default: nil
        }
    }
}

/// A Core that answers each history request with the next page, after `before` runs with the page's index.
private struct PagedTransport: ClientTransport {
    let pages: [String]
    let before: @Sendable (Int) async -> Void
    private let sent = OSAllocatedUnfairLock(initialState: 0)

    init(_ pages: [String], before: @escaping @Sendable (Int) async -> Void) {
        self.pages = pages
        self.before = before
    }

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (
        HTTPResponse, HTTPBody?
    ) {
        let page = sent.withLock { sent in
            defer { sent += 1 }
            return sent
        }
        await before(page)
        return (HTTPResponse(status: .ok), HTTPBody(pages[page]))
    }
}
