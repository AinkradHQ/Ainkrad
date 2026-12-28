import Foundation
import HTTPTypes
import Testing

@testable import AinkradKit

/// Pairing: the link `ainkrad-core pair` prints, and the claim that trades its code for a token.
struct PairingTests {
    @Test func aLinkCarriesTheCoreAndTheCode() throws {
        let link = try PairingLink(" ainkrad://pair?core=https://home.example:7420/&code=K7QF-2M9X\n")
        #expect(link.endpoint.url.absoluteString == "https://home.example:7420")
        #expect(link.code == "K7QF-2M9X")
    }

    @Test(arguments: [
        ("https://home.example", PairingLink.Invalid.notALink),
        ("ainkrad://open?core=https://home.example&code=A", .notALink),
        ("ainkrad://pair?core=https://home.example", .notALink),
        ("ainkrad://pair?core=http://home.example&code=A", .endpoint(.insecure(host: "home.example"))),
    ])
    func otherTextIsNoLink(text: String, error: PairingLink.Invalid) {
        #expect(throws: error) { try PairingLink(text) }
    }

    @Test func pairChecksTheCoreThenClaimsTheCodeWithoutAToken() async throws {
        let transport = ScriptedTransport([
            .json(200, #"{"ok":true,"api":1,"version":"0.1.0","name":"Home"}"#),
            .json(
                200,
                #"{"token":"ak_app_new","device":{"id":"dev_1","name":"Studio","kind":"app","platform":"macos-arm64","created_at":"2026-12-04T10:00:00Z"}}"#
            ),
        ])
        let paired = try await CoreConnection.pair(
            at: CoreEndpoint("http://127.0.0.1:7420"), code: "K7QF-2M9X", name: "Studio", platform: "macos-arm64",
            transport: transport
        )
        #expect(paired.token == "ak_app_new")
        #expect(paired.core.name == "Home")
        let requests = await transport.requests
        #expect(requests.map(\.path) == ["/health", "/pair/claim"])
        #expect(requests.allSatisfy { $0.headerFields[.authorization] == nil })
    }

    @Test func aCoreOnAnotherAPIIsNotClaimed() async throws {
        let transport = ScriptedTransport([.json(200, #"{"ok":true,"api":2,"version":"0.9.0","name":"Home"}"#)])
        await #expect(throws: CoreError.incompatible(coreAPI: 2)) {
            try await CoreConnection.pair(
                at: CoreEndpoint("http://127.0.0.1:7420"), code: "A", name: "Studio", platform: "macos-arm64",
                transport: transport
            )
        }
        #expect(await transport.requests.count == 1)
    }
}

/// A Core's announcement becomes a nearby Core only when its `url` is one the app may use.
struct DiscoveryTests {
    @Test func anAnnouncementWithAUsableURLIsANearbyCore() throws {
        let core = try #require(NearbyCore(name: "home", txt: ["url": "https://home.example:7420", "api": "1"]))
        #expect(core.endpoint.url.absoluteString == "https://home.example:7420")
        #expect(NearbyCore(name: "home", txt: [:]) == nil)
        #expect(NearbyCore(name: "home", txt: ["url": "http://home.example"]) == nil)
    }
}

/// Only Cores that answer, with the name they announce, are listed.
struct DiscoveryLivenessTests {
    @Test func aCoreIsListedOnlyWhenItAnswersWithItsName() async throws {
        let home = NearbyCore(name: "home", endpoint: try CoreEndpoint("https://home.example"))
        let gone = NearbyCore(name: "gone", endpoint: try CoreEndpoint("https://gone.example"))
        let other = NearbyCore(name: "studio", endpoint: try CoreEndpoint("http://127.0.0.1:7420"))
        let answers: [String: String] = ["home.example": "home", "127.0.0.1": "this-mac"]
        let alive = await CoreDiscovery.answering([gone, other, home]) { answers[$0.url.host() ?? ""] }
        #expect(alive == [home])
    }
}

/// Addresses as people type them, and as the app shows them.
struct TypedEndpointTests {
    @Test(arguments: [
        ("core.example", "https://core.example"),
        ("core.example:7420", "https://core.example:7420"),
        ("localhost:7420", "http://localhost:7420"),
        ("127.0.0.1:7420", "http://127.0.0.1:7420"),
        ("[::1]:7420", "http://[::1]:7420"),
        ("fe80::1", "https://[fe80::1]"),
        ("https://core.example/", "https://core.example"),
    ])
    func typedAddressesGetTheirScheme(typed: String, url: String) throws {
        #expect(try CoreEndpoint(typed: typed).url.absoluteString == url)
    }

    @Test func displayAndShortName() throws {
        let endpoint = try CoreEndpoint("https://home-core.local:7420")
        #expect(endpoint.display == "home-core.local:7420")
        #expect(endpoint.shortName == "home-core")
        #expect(try CoreEndpoint("http://[::1]:7420").display == "[::1]:7420")
        #expect(try CoreEndpoint("http://127.0.0.1:7420").isLoopback)
    }

    @Test func aPairingLinkHostIgnoresCase() throws {
        #expect(try PairingLink("AINKRAD://PAIR?core=https://core.example&code=K7QF-2M9X").code == "K7QF-2M9X")
    }
}
