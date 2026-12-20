import Foundation
import Network
import Testing

@testable import AinkradKit

/// Nothing Core answers is cached (audit L-1): its answers carry the device token and every note body.
struct CoreSessionTests {
    @Test func aCallThroughTheClientLeavesNothingInAnyCache() async throws {
        let server = try CacheableServer()
        let port = try await server.start()
        defer { server.stop() }
        let endpoint = try CoreEndpoint("http://127.0.0.1:\(port)")
        let health = try await CoreConnection(endpoint: endpoint, token: "ak_app_secret").connect()
        #expect(health.name == "Home")

        let request = URLRequest(url: endpoint.apiURL.appending(path: "health"))
        // URLCache stores on its own queue: give it time to do so, if it would.
        try await Task.sleep(for: .milliseconds(300))
        #expect(URLCache.shared.cachedResponse(for: request) == nil)
        #expect(URLSession.core.configuration.urlCache == nil)
        #expect(URLSession.core.configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }
}

/// Answers every request with Core's health, marked cacheable for an hour.
private final class CacheableServer: @unchecked Sendable {
    // @unchecked: every stored property is a `let`; the listener's handlers run on `queue`.
    private let listener: NWListener
    private let queue = DispatchQueue(label: "cacheable-server")

    init() throws { listener = try NWListener(using: .tcp, on: .any) }

    func start() async throws -> UInt16 {
        let body = #"{"ok":true,"api":1,"version":"0.1.0","name":"Home"}"#
        let reply = Data(
            ("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nCache-Control: public, max-age=3600\r\n"
                + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)").utf8)
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        return try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: done.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error): done.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }
}
