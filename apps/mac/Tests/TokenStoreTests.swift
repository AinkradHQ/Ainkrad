import AinkradKit
import Testing

/// The Keychain works for this app as it is signed: a save, a read and a remove of a throwaway item.
struct TokenStoreTests {
    @Test func theKeychainKeepsAToken() throws {
        let store = KeychainTokenStore(service: "io.ainkrad.core-token.tests")
        let endpoint = try CoreEndpoint("http://127.0.0.1:1")
        try store.save("ak_app_test", for: endpoint)
        #expect(try store.token(for: endpoint) == "ak_app_test")
        try store.removeToken(for: endpoint)
        #expect(try store.token(for: endpoint) == nil)
    }
}
