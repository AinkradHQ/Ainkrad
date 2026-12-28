import OpenAPIRuntime

/// Core's live events (`GET /events/stream`) as one endless sequence that survives dropped
/// connections: it reconnects with ``Backoff`` and resumes with `Last-Event-ID`, so no event is
/// missed or repeated. When Core can no longer replay what was missed it yields
/// ``CoreEvent/resync`` and carries on from the newest event.
///
/// It ends when the task reading it is cancelled, and throws only
/// ``CoreError/unauthenticated``: the token was revoked, so retrying can't help. Every other
/// failure is retried.
public struct EventStream: AsyncSequence, Sendable {
    public typealias Element = CoreEvent
    public typealias Failure = CoreError

    let connection: CoreConnection
    let after: Int?
    var backoff = Backoff()

    public func makeAsyncIterator() -> Iterator {
        Iterator(connection: connection, cursor: after, backoff: backoff)
    }

    public struct Iterator: AsyncIteratorProtocol {
        private let connection: CoreConnection
        private let backoff: Backoff
        /// The last event id read: where a reconnect resumes.
        private var cursor: Int?
        private var messages: ServerSentEventLines.AsyncIterator?
        private var connectedAt: ContinuousClock.Instant?
        /// Waits since the link was last healthy; `nil` before the first try, which doesn't wait.
        private var failures: Int?
        /// The link state last reported, so each change is yielded once.
        private var reported: Bool?

        init(connection: CoreConnection, cursor: Int?, backoff: Backoff) {
            self.connection = connection
            self.cursor = cursor
            self.backoff = backoff
        }

        public mutating func next() async throws(CoreError) -> CoreEvent? {
            while !Task.isCancelled {
                guard var open = messages else {
                    do {
                        if let failures {
                            self.failures = failures + 1
                            try await Task.sleep(for: backoff.wait(afterFailures: failures))
                        }
                        messages = try await connection.openEvents(after: cursor).makeAsyncIterator()
                        connectedAt = .now
                        if let change = report(true) { return change }
                    } catch CoreError.cursorExpired {
                        // Start again from the newest event; the stores reload what was missed.
                        cursor = nil
                        return .resync
                    } catch CoreError.unauthenticated {
                        throw .unauthenticated
                    } catch {
                        // Cancelled while waiting, or Core unreachable: the loop decides.
                        failures = failures ?? 0
                        if !Task.isCancelled, let change = report(false) { return change }
                    }
                    continue
                }
                do {
                    guard let message = try await open.next() else {
                        dropped()
                        if let change = report(false) { return change }
                        continue
                    }
                    messages = open
                    if let id = message.id.flatMap(Int.init) { cursor = id }
                    // An unreadable event is skipped rather than ending the stream: one bad
                    // payload mustn't cut the app off from every later change.
                    guard let event = try? CoreEvent(message) else { continue }
                    return event
                } catch {
                    dropped()
                    if !Task.isCancelled, let change = report(false) { return change }
                }
            }
            return nil
        }

        /// `.link(up)` when that differs from what was last reported.
        private mutating func report(_ up: Bool) -> CoreEvent? {
            guard reported != up else { return nil }
            reported = up
            return .link(up)
        }

        /// The connection ended: reconnect, fast again if it had been healthy for a while.
        private mutating func dropped() {
            messages = nil
            let stable = connectedAt.map { $0.duration(to: .now) >= backoff.stableFor } ?? false
            failures = stable ? 0 : failures ?? 0
        }
    }
}
