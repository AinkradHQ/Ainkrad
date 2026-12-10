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

/// A Core that is announced but doesn't answer is never listed.
struct DiscoveryLivenessTests {
    @Test func aCoreThatDoesNotAnswerIsDropped() async throws {
        // Port 9 on this Mac: nothing listens, so the check is refused at once.
        let gone = NearbyCore(name: "gone", endpoint: try CoreEndpoint("http://127.0.0.1:9"))
        #expect(await CoreDiscovery.answering([gone]).isEmpty)
    }
}
