import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// Setup: addresses as people type them, the words for what went wrong, and when the card shows.
@MainActor
struct SetupTests {
    @Test(arguments: [
        ("home-core.local:7420", "https://home-core.local:7420"),
        ("127.0.0.1:7420", "http://127.0.0.1:7420"),
        ("localhost:7420/", "http://localhost:7420"),
        ("https://core.example", "https://core.example"),
    ])
    func addressesWithoutASchemeGetOne(typed: String, url: String) throws {
        #expect(try CoreEndpoint(typed: typed).url.absoluteString == url)
    }

    @Test func aPlainHTTPAddressElsewhereIsRefused() {
        #expect(throws: CoreEndpoint.Invalid.insecure(host: "core.example")) {
            try CoreEndpoint(typed: "http://core.example")
        }
    }

    @Test func problemsSayWhatToDo() throws {
        let endpoint = try CoreEndpoint("https://home-core.local:7420")
        #expect(Problem(CoreError.invalid(message: "", fields: [:])).title == "That code didn't work.")
        #expect(Problem(CoreError.unreachable, endpoint: endpoint).title == "Can't reach home-core.local:7420.")
        #expect(Problem(CoreError.incompatible(coreAPI: 0)).title == "This Core is too old for the app.")
        #expect(Problem(CoreError.incompatible(coreAPI: 99)).title == "This app is too old for the Core.")
        #expect(Problem(CoreError.rateLimited(message: "")).warning)
        #expect(Problem(PairingLink.Invalid.notALink).title == "That isn't a pairing link.")
    }

    @Test func theCardWaitsForTheLaunchReconnectThenShowsUntilPaired() async {
        let scratch = Scratch()
        let account = CoreAccount(
            shell: ShellModel(defaults: scratch.defaults), defaults: scratch.defaults, tokens: NoTokens())
        let setup = SetupModel(account: account)
        #expect(!setup.visible)
        await account.restore()
        #expect(setup.visible)
        setup.finish()
        #expect(!setup.visible)
    }

    @Test func connectNeedsALinkOrBothFields() {
        let scratch = Scratch()
        let setup = SetupModel(
            account: CoreAccount(
                shell: ShellModel(defaults: scratch.defaults), defaults: scratch.defaults, tokens: NoTokens()))
        #expect(!setup.canConnect)
        setup.linkText = "ainkrad://pair?core=https://home-core.local:7420&code=K7QF-2M9X"
        #expect(setup.canConnect)
        setup.go(.manual)
        setup.address = "home-core.local:7420"
        #expect(!setup.canConnect)
        setup.code = "K7QF-2M9X"
        #expect(setup.canConnect)
    }

    @Test func aCopiedPairingLinkIsOfferedAndOtherTextIsIgnored() {
        let scratch = Scratch()
        let setup = SetupModel(
            account: CoreAccount(
                shell: ShellModel(defaults: scratch.defaults), defaults: scratch.defaults, tokens: NoTokens()))
        setup.noticed(clipboard: "some notes")
        setup.noticed(clipboard: nil)
        #expect(setup.copied == nil)
        setup.noticed(clipboard: "  ainkrad://pair?core=https://home-core.local:7420&code=K7QF-2M9X\n")
        #expect(setup.copied?.code == "K7QF-2M9X")
        #expect(setup.page == .connect)
    }

    @Test func aNearbyCoreAsksOnlyForItsCode() throws {
        let scratch = Scratch()
        let setup = SetupModel(
            account: CoreAccount(
                shell: ShellModel(defaults: scratch.defaults), defaults: scratch.defaults, tokens: NoTokens()))
        setup.pick(NearbyCore(name: "home-core", endpoint: try CoreEndpoint("https://home-core.local:7420")))
        #expect(setup.page == .code)
        #expect(!setup.canConnect)
        setup.code = "K7QF-2M9X"
        #expect(setup.canConnect)
        setup.go(.connect)
        #expect(setup.picked == nil)
    }
}

/// A token store with nothing in it, that keeps nothing.
private struct NoTokens: TokenStore {
    func token(for endpoint: CoreEndpoint) throws -> String? { nil }
    func save(_ token: String, for endpoint: CoreEndpoint) throws {}
    func removeToken(for endpoint: CoreEndpoint) throws {}
}

/// Until Setup is done, nothing behind it answers.
@MainActor
struct ShellLockTests {
    @Test func aLockedShellRunsNothingAndClosesWhatWasOpen() {
        let scratch = Scratch()
        let shell = ShellModel(defaults: scratch.defaults)
        shell.launcherOpen = true
        shell.locked = true
        #expect(!shell.launcherOpen)
        #expect(!shell.stripInFront)
        shell.run(.goTo)
        shell.go(.sessions)
        #expect(!shell.launcherOpen)
        #expect(shell.route == .home)
        shell.locked = false
        shell.go(.sessions)
        #expect(shell.route == .sessions)
    }
}
