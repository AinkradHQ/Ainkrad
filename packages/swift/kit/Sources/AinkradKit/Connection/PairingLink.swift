import Foundation

/// The link `ainkrad-core pair` prints, `ainkrad://pair?core=<url>&code=<code>`: a Core and a one-time code in one
/// paste, or one click when the app handles `ainkrad://`.
public struct PairingLink: Hashable, Sendable {
    /// Why text isn't a pairing link.
    public enum Invalid: Error, Equatable, Sendable {
        /// Not an `ainkrad://pair` link with a code.
        case notALink
        /// The link's Core address can't be used (see ``CoreEndpoint``).
        case endpoint(CoreEndpoint.Invalid)
    }

    public let endpoint: CoreEndpoint
    public let code: String

    /// Reads `text` as pasted; surrounding spaces don't matter.
    public init(_ text: String) throws(Invalid) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed), parts.scheme?.lowercased() == "ainkrad",
            parts.host?.lowercased() == "pair"
        else { throw .notALink }
        let value = { (name: String) in
            parts.queryItems?.first { $0.name == name }?.value?.trimmingCharacters(in: .whitespaces) ?? ""
        }
        let core = value("core")
        let code = value("code")
        guard !core.isEmpty, !code.isEmpty else { throw .notALink }
        do { endpoint = try CoreEndpoint(core) } catch { throw .endpoint(error) }
        self.code = code
    }
}
