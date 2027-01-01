import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

@testable import AinkradKit

/// The live stream reconnects, resumes, resyncs and stops the way contracts §Events asks.
struct EventStreamTests {
    @Test func parsesCoreFramingWithCommentsCRLFAndMultiLineData() async throws {
        let text =
            ": keepalive\r\n\r\n"
            + "event: session.update\r\nid: 7\r\n"
            + #"data: {"seq":7,"at":"2026-12-04T10:00:00.25Z","kind":"session.update","subject":"ses_1","#
            + "\r\n"
            + #"data: "data":{"seq":3,"at":"2026-12-04T10:00:00Z","kind":"user","data":{"text":"Hi"}}}"#
            + "\r\n\r\n: keepalive\n\n"
        var events: [Event] = []
        for try await message in HTTPBody(text).asDecodedServerSentEvents() {
            if case .event(let event) = try CoreEvent(message) { events.append(event) }
        }
        let event = try #require(events.first)
        #expect(events.count == 1)
        #expect(event.seq == 7 && event.kind == "session.update" && event.subject == "ses_1")
        #expect(event.at == Date(timeIntervalSince1970: 1_796_378_400.25))
        let row = try event.data(as: SessionUpdateRow.self)
        #expect(row.seq == 3 && row.update == .user(text: "Hi", attachments: []))
    }

    @Test func reconnectsAndResumesAfterTheLastID() async throws {
        let transport = ScriptedTransport([.events(1, 2), .failure(.networkConnectionLost), .events(3)])
        let seqs = try await read(3, from: transport, after: nil)
        #expect(seqs == ["1", "2", "3"])
        #expect(try await resumedFrom(transport) == [nil, "2", "2"])
    }

    @Test func anExpiredCursorResyncsAndStartsFromNow() async throws {
        let transport = ScriptedTransport([
            .json(410, #"{"error":{"code":"cursor_expired","message":"Those events are gone."}}"#),
            .events(90),
        ])
        #expect(try await read(2, from: transport, after: 5) == ["resync", "90"])
        #expect(try await resumedFrom(transport) == ["5", nil])
    }

    @Test func aRevokedTokenEndsTheStream() async throws {
        let transport = ScriptedTransport([.json(401, #"{"error":{"code":"unauthenticated","message":"Revoked."}}"#)])
        await #expect(throws: CoreError.unauthenticated) { try await read(1, from: transport, after: nil) }
    }

    @Test func reportsTheLinkOnceEachTimeItChanges() async throws {
        let transport = ScriptedTransport([.failure(.cannotConnectToHost), .failure(.cannotConnectToHost), .events(1)])
        var seen: [String] = []
        for try await message in fastStream(try connection(transport), after: nil) {
            switch message {
            case .link(let up): seen.append(up ? "up" : "down")
            case .event(let event): seen.append(String(event.seq))
            case .resync: seen.append("resync")
            }
            if seen.count == 3 { break }
        }
        #expect(seen == ["down", "up", "1"])
    }

    @Test func cancellingEndsItCleanly() async throws {
        let (body, input) = AsyncStream<ArraySlice<UInt8>>.makeStream()
        input.yield(ArraySlice(sse(1).utf8))  // then stays open, like a quiet Core
        let transport = ScriptedTransport([.response(status: 200, body: HTTPBody(body, length: .unknown))])
        let stream = fastStream(try connection(transport), after: nil)
        let reader = Task {
            var count = 0
            for try await message in stream { if case .event = message { count += 1 } }
            return count
        }
        while await transport.requests.isEmpty { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        reader.cancel()
        #expect(try await reader.value == 1)
    }

    @Test func backoffDoublesToItsCapWithJitter() {
        let backoff = Backoff()
        #expect((.milliseconds(250)...(.milliseconds(500))).contains(backoff.wait(afterFailures: 0)))
        #expect((.seconds(1)...(.seconds(2))).contains(backoff.wait(afterFailures: 2)))
        #expect((.seconds(15)...(.seconds(30))).contains(backoff.wait(afterFailures: 40)))
    }

    /// The first `count` events' ids, or "resync".
    private func read(_ count: Int, from transport: ScriptedTransport, after seq: Int?) async throws -> [String] {
        var seen: [String] = []
        for try await event in fastStream(try connection(transport), after: seq) {
            switch event {
            case .event(let event): seen.append(String(event.seq))
            case .resync: seen.append("resync")
            case .link: continue
            }
            if seen.count == count { break }
        }
        return seen
    }

    /// The `Last-Event-ID` each request sent.
    private func resumedFrom(_ transport: ScriptedTransport) async throws -> [String?] {
        let header = try #require(HTTPField.Name("Last-Event-ID"))
        return await transport.requests.map { $0.headerFields[header] }
    }

    private func fastStream(_ connection: CoreConnection, after seq: Int?) -> EventStream {
        var stream = connection.events(after: seq)
        stream.backoff = Backoff(min: .milliseconds(1), max: .milliseconds(2))
        return stream
    }
}
