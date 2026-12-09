import Foundation

/// Where a Core lives, checked before any token is sent to it: `https` only, because the bearer
/// token would otherwise cross the network in the clear. Plain `http` is allowed only on this
/// computer's loopback, where `ak dev` runs Core.
public struct CoreEndpoint: Hashable, Sendable {
    /// Why a URL can't be a Core endpoint.
    public enum Invalid: Error, Equatable, Sendable {
        /// Not a URL with a host, like `core.example` without a scheme.
        case notAURL
        /// A scheme other than `https` or `http`.
        case unsupportedScheme(String)
        /// `http` to a host that isn't loopback: the token would travel unencrypted.
        case insecure(host: String)
    }

    /// The hosts `http` is allowed for.
    private static let loopbackHosts: Set<String> = ["127.0.0.1", "::1", "[::1]", "localhost"]

    /// The Core's base URL, without a trailing slash, like `https://core.example`.
    public let url: URL

    /// Checks `text`, as typed or pasted (surrounding spaces and a trailing slash are dropped).
    public init(_ text: String) throws(Invalid) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed), let host = parts.host?.lowercased(), !host.isEmpty
        else { throw .notAURL }
        let scheme = parts.scheme?.lowercased() ?? ""
        switch scheme {
        case "https": break
        case "http" where Self.loopbackHosts.contains(host): break
        case "http": throw .insecure(host: host)
        default: throw .unsupportedScheme(scheme)
        }
        parts.scheme = scheme
        parts.host = host
        // Credentials, a query or a fragment have no meaning for a Core and would leak into logs.
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.url else { throw .notAURL }
        self.url = url
    }

    /// Where the REST API lives: every route is under `/api`.
    var apiURL: URL { url.appending(path: "api") }
}
