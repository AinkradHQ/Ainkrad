import Foundation
import Security

/// Keeps the app's device token for a Core. A protocol so tests, and later other platforms, can
/// keep it elsewhere. Implementations never log the token.
public protocol TokenStore: Sendable {
    /// The token saved for `endpoint`, or `nil` when this device isn't paired with it.
    func token(for endpoint: CoreEndpoint) throws -> String?
    /// Saves `token` for `endpoint`, replacing any earlier one.
    func save(_ token: String, for endpoint: CoreEndpoint) throws
    /// Forgets the token for `endpoint`; nothing happens when there is none.
    func removeToken(for endpoint: CoreEndpoint) throws
}

/// The token in the Keychain, as a generic password per Core (security spec: app token in the
/// Keychain). It never syncs to other devices or into backups restored elsewhere.
public struct KeychainTokenStore: TokenStore {
    /// A Keychain call failed with this `OSStatus`.
    public struct Failure: Error, Equatable, Sendable {
        public let status: OSStatus
    }

    private let service: String

    /// `service` groups this app's items; tests pass their own so they never touch the real one.
    public init(service: String = "io.ainkrad.core-token") {
        self.service = service
    }

    public func token(for endpoint: CoreEndpoint) throws -> String? {
        var query = baseQuery(for: endpoint)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    public func save(_ token: String, for endpoint: CoreEndpoint) throws {
        let value: [String: Any] = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(baseQuery(for: endpoint) as CFDictionary, value as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw Failure(status: status) }
        var item = baseQuery(for: endpoint)
        item.merge(value) { _, new in new }
        // After first unlock, not "when unlocked": the event stream reconnects while the screen
        // is locked, and it needs the token to do so. "This device only" keeps it off other Macs.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure(status: added) }
    }

    public func removeToken(for endpoint: CoreEndpoint) throws {
        let status = SecItemDelete(baseQuery(for: endpoint) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }

    private func baseQuery(for endpoint: CoreEndpoint) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: endpoint.url.absoluteString,
            // The macOS file keychain ignores accessibility; the data protection one honours it.
            kSecUseDataProtectionKeychain as String: true,
        ]
    }
}
