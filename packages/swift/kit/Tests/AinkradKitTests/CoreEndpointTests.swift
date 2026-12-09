import Testing

@testable import AinkradKit

/// The token only ever goes to https, or to plain http on this computer.
struct CoreEndpointTests {
    @Test(arguments: [
        ("https://core.example", "https://core.example"),
        (" HTTPS://Core.Example/ ", "https://core.example"),
        ("https://core.example:8443/ainkrad/", "https://core.example:8443/ainkrad"),
        ("http://127.0.0.1:7420", "http://127.0.0.1:7420"),
        ("http://localhost:7420/", "http://localhost:7420"),
        ("http://[::1]:7420", "http://[::1]:7420"),
        ("https://me:secret@core.example/?a=1#top", "https://core.example"),
    ])
    func acceptsHTTPSAndLoopback(text: String, url: String) throws {
        #expect(try CoreEndpoint(text).url.absoluteString == url)
    }

    @Test func apiLivesUnderAPI() throws {
        #expect(try CoreEndpoint("https://core.example/x").apiURL.absoluteString == "https://core.example/x/api")
    }

    @Test func rejectsEverythingElse() {
        #expect(throws: CoreEndpoint.Invalid.insecure(host: "core.example")) { try CoreEndpoint("http://core.example") }
        #expect(throws: CoreEndpoint.Invalid.insecure(host: "192.168.1.5")) {
            try CoreEndpoint("http://192.168.1.5:7420")
        }
        #expect(throws: CoreEndpoint.Invalid.unsupportedScheme("ftp")) { try CoreEndpoint("ftp://core.example") }
        #expect(throws: CoreEndpoint.Invalid.notAURL) { try CoreEndpoint("core.example") }
        #expect(throws: CoreEndpoint.Invalid.notAURL) { try CoreEndpoint("") }
    }
}
