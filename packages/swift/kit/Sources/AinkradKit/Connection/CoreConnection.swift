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

    /// `transport` is for tests; the app uses `URLSession`, which streams response bodies, as
    /// the event stream needs.
    public init(endpoint: CoreEndpoint, token: String, transport: any ClientTransport = URLSessionTransport()) {
        self.endpoint = endpoint
        client = Client(
            serverURL: endpoint.apiURL,
            configuration: Configuration(dateTranscoder: RFC3339()),
            transport: transport,
            middlewares: [BearerAuthentication(token: token), ErrorMapping()]
        )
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
        _ operation: (Client) async throws -> Value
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
