import Foundation
import Testing

@testable import AinkradKit

/// Talks to a real dev Core (`ak dev core`), only when asked:
/// `AINKRAD_LIVE_CORE=http://127.0.0.1:7420 AINKRAD_LIVE_TOKEN=ak_app_… ak test kit`.
/// Needs a Core with some history (run one session first), since it replays from the oldest
/// event kept. The token comes from the environment only, never from a file.
@Suite(.enabled(if: LiveCore.isConfigured, "set AINKRAD_LIVE_CORE and AINKRAD_LIVE_TOKEN to run"))
struct LiveCoreTests {
    @Test(.timeLimit(.minutes(1)))
    func connectsAndStreamsEvents() async throws {
        let core = CoreConnection(endpoint: try CoreEndpoint(LiveCore.url), token: LiveCore.token)
        let health = try await core.connect()
        #expect(health.api == CoreConnection.supportedAPI)
        var events: [Event] = []
        for try await item in core.events(after: 0) {
            guard case .event(let event) = item else { continue }
            events.append(event)
            if events.count == 3 { break }
        }
        #expect(!events.isEmpty)
        #expect(events.map(\.seq) == events.map(\.seq).sorted())
    }
}

private enum LiveCore {
    static let url = ProcessInfo.processInfo.environment["AINKRAD_LIVE_CORE"] ?? ""
    static let token = ProcessInfo.processInfo.environment["AINKRAD_LIVE_TOKEN"] ?? ""
    static var isConfigured: Bool { !url.isEmpty && !token.isEmpty }
}
