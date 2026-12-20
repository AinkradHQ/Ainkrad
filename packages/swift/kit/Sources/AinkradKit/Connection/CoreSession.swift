import Foundation
import OpenAPIURLSession

extension URLSession {
    /// The one session every request to Core goes through: API calls, the event stream, terminal sockets, discovery.
    /// Nothing it fetches is cached, on disk or in memory: Core's answers carry the device token (pairing) and every
    /// note body, and the Keychain is the only place the token may live.
    public static let core: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()
}

extension URLSessionTransport {
    /// The generated client's transport on ``Foundation/URLSession/core``.
    public static var core: URLSessionTransport { URLSessionTransport(configuration: .init(session: .core)) }
}
