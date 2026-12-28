import Foundation
import OpenAPIRuntime
import OpenAPIURLSession

/// This app's link to one Core: the endpoint, the device token, the generated API client and
/// the live event stream. An actor so every feature shares one client and one token.
public actor CoreConnection {
    /// The `api` version this build speaks (contracts: `GET /health`). Core bumps it only for a
    /// breaking change, so any other value means one side must be updated.
    public static let supportedAPI = 1

    public let endpoint: CoreEndpoint
    private let client: Client
    /// The device token, for the one request the generated client can't make: a terminal's attach socket.
    let token: String

    /// `transport` is for tests; the app uses `URLSession`, which streams response bodies, as
    /// the event stream needs.
    public init(endpoint: CoreEndpoint, token: String, transport: any ClientTransport = URLSessionTransport.core) {
        self.init(
            endpoint: endpoint, token: token, middlewares: [BearerAuthentication(token: token), ErrorMapping()],
            transport: transport)
    }

    private init(
        endpoint: CoreEndpoint, token: String, middlewares: [any ClientMiddleware], transport: any ClientTransport
    ) {
        self.endpoint = endpoint
        self.token = token
        client = Client(
            serverURL: endpoint.apiURL,
            configuration: Configuration(dateTranscoder: RFC3339()),
            transport: transport,
            middlewares: middlewares
        )
    }

    /// What pairing gives back: the device token to keep (``TokenStore``) and what the Core said about itself.
    public struct Pairing: Sendable {
        public let token: String
        /// This app's id among Core's devices: `device.revoked` with it means the token no longer works.
        public let deviceID: String
        public let core: Components.Schemas.Health
    }

    /// Pairs this app with the Core at `endpoint`: checks it speaks this build's API, then trades the one-time `code`
    /// for a device token. Save the token (``TokenStore``) and connect with it. A wrong or used code is
    /// ``CoreError/invalid(message:fields:)`` with a `code` field.
    public static func pair(
        at endpoint: CoreEndpoint,
        code: String,
        name: String,
        platform: String,
        transport: any ClientTransport = URLSessionTransport.core
    ) async throws(CoreError) -> Pairing {
        // No token yet: claiming is open, and the health check never needs one.
        let core = CoreConnection(endpoint: endpoint, token: "", middlewares: [ErrorMapping()], transport: transport)
        let health = try await core.connect()
        let paired = try await core.call {
            try await $0.claimPairing(body: .json(.init(code: code, name: name, kind: .app, platform: platform)))
                .ok.body.json
        }
        return Pairing(token: paired.token, deviceID: paired.device.id, core: health)
    }

    /// Checks that Core is up and speaks this build's API, and returns what it said about
    /// itself. Throws ``CoreError/incompatible(coreAPI:)`` when the versions differ.
    @discardableResult
    public func connect() async throws(CoreError) -> Components.Schemas.Health {
        let health = try await call { try await $0.getHealth().ok.body.json }
        guard health.api == Self.supportedAPI else { throw .incompatible(coreAPI: health.api) }
        return health
    }

    /// Runs one call on the generated client, with any failure as a ``CoreError``. Non-2xx
    /// responses are thrown before the operation returns, so `.ok` on its result is safe.
    ///
    ///     let projects = try await connection.call { try await $0.listProjects().ok.body.json }
    public func call<Value: Sendable>(
        _ operation: @Sendable (Client) async throws -> Value
    ) async throws(CoreError) -> Value {
        do {
            return try await operation(client)
        } catch {
            throw CoreError(error)
        }
    }

    /// Live events from now on, or after `seq` when given. See ``EventStream``.
    public nonisolated func events(after seq: Int? = nil) -> EventStream {
        EventStream(connection: self, after: seq)
    }

    /// Opens `GET /events/stream` once, resuming after `seq`.
    func openEvents(after seq: Int?) async throws(CoreError) -> ServerSentEventLines {
        let body = try await call {
            try await $0.streamEvents(headers: .init(lastEventID: seq)).ok.body.textEventStream
        }
        return body.asDecodedServerSentEvents()
    }
}

/// The parsed events of one `GET /events/stream` response.
typealias ServerSentEventLines = ServerSentEventsDeserializationSequence<
    ServerSentEventsLineDeserializationSequence<HTTPBody>
>
