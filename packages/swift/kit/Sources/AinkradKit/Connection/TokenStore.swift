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
        try withKeychain { protected in
            var query = baseQuery(for: endpoint, protected: protected)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecItemNotFound { return (status, nil) }
            return (status, (item as? Data).map { String(decoding: $0, as: UTF8.self) })
        }
    }

    public func save(_ token: String, for endpoint: CoreEndpoint) throws {
        try withKeychain { protected in
            let value: [String: Any] = [kSecValueData as String: Data(token.utf8)]
            let query = baseQuery(for: endpoint, protected: protected)
            let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
            guard status == errSecItemNotFound else { return (status, ()) }
            var item = query
            item.merge(value) { _, new in new }
            // After first unlock, not "when unlocked": the event stream reconnects while the screen
            // is locked, and it needs the token to do so. "This device only" keeps it off other Macs.
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return (SecItemAdd(item as CFDictionary, nil), ())
        }
    }

    public func removeToken(for endpoint: CoreEndpoint) throws {
        try withKeychain { protected in
            let status = SecItemDelete(baseQuery(for: endpoint, protected: protected) as CFDictionary)
            return (status == errSecItemNotFound ? errSecSuccess : status, ())
        }
    }

    /// Runs `body` on the data protection keychain when this build may use it, else on the login keychain.
    private func withKeychain<Value>(_ body: (_ protected: Bool) -> (OSStatus, Value)) throws -> Value {
        let (status, value) = body(Self.dataProtection)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
        return value
    }

    /// The data protection keychain needs an app identifier or access group in the signature. Ad hoc signed dev builds
    /// have neither: there it fails to write (`errSecMissingEntitlement`) and finds nothing on read, so they use the
    /// login keychain.
    private static let dataProtection: Bool = {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return ["com.apple.application-identifier", "keychain-access-groups"].contains {
            SecTaskCopyValueForEntitlement(task, $0 as CFString, nil) != nil
        }
        #else
        return true
        #endif
    }()

    private func baseQuery(for endpoint: CoreEndpoint, protected: Bool) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: endpoint.url.absoluteString,
            // The macOS file keychain ignores accessibility; the data protection one honours it.
            kSecUseDataProtectionKeychain as String: protected,
        ]
    }
}
