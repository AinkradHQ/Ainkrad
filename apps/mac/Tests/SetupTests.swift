import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// Setup: the words for what went wrong, and when the card shows.
@MainActor
struct SetupTests {
    @Test func problemsSayWhatToDo() throws {
        let endpoint = try CoreEndpoint("https://home-core.local:7420")
        #expect(SetupProblem(CoreError.invalid(message: "", fields: [:])).title == "That code didn't work.")
        #expect(SetupProblem(CoreError.unreachable, endpoint: endpoint).title == "Can't reach home-core.local:7420.")
        #expect(SetupProblem(CoreError.incompatible(coreAPI: 0)).title == "This Core is too old for the app.")
        #expect(SetupProblem(CoreError.incompatible(coreAPI: 99)).title == "This app is too old for the Core.")
        #expect(SetupProblem(CoreError.rateLimited(message: "")).warning)
        #expect(SetupProblem(PairingLink.Invalid.notALink).title == "That isn't a pairing link.")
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

    /// The field took any length, and Core then said the code was wrong (2027-01-02 walk).
    @Test(arguments: [
        ("k7qf2m9x", "K7QF-2M9X"), ("K7QF-2M9X", "K7QF-2M9X"), (" k7qf 2m9x\n", "K7QF-2M9X"), ("k7q", "K7Q"),
        ("K7QF-", "K7QF"), ("K7QF-2M9X-AND-MORE", "K7QF-2M9X"), ("", ""),
    ])
    func aTypedPairingCodeTakesCoresShape(typed: String, shown: String) {
        #expect(SetupModel.shaped(typed) == shown)
        let scratch = Scratch()
        let setup = SetupModel(
            account: CoreAccount(
                shell: ShellModel(defaults: scratch.defaults), defaults: scratch.defaults, tokens: NoTokens()))
        setup.code = typed
        #expect(setup.code == shown)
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

    /// This Mac's join: each printed line comes through whole, and a failure ends with the line that says why.
    @Test func theMacJoinPassesItsLinesAndWhyItFailed() async throws {
        let script = FileManager.default.temporaryDirectory.appending(path: "join-\(UUID().uuidString).sh")
        defer { try? FileManager.default.removeItem(at: script) }
        try "printf 'Downloading ainkrad...\\n'; sleep 0.2; printf 'error: Couldn'\\''t download it.\\n'; exit 1\n"
            .write(to: script, atomically: true, encoding: .utf8)
        var lines: [String] = []
        let ended: (ok: Bool, last: String?) = await withCheckedContinuation { done in
            let started = MacJoin().start(
                url: script, line: { lines.append($0) }, ended: { done.resume(returning: ($0, $1)) })
            if !started { done.resume(returning: (false, nil)) }
        }
        #expect(lines == ["Downloading ainkrad...", "error: Couldn't download it."])
        #expect(!ended.ok)
        #expect(ended.last == "error: Couldn't download it.")
    }

    /// A download that fails ends the join as failed: `curl | sh` would have hidden it behind sh's status.
    @Test func aFailedDownloadFailsTheMacJoin() async {
        let missing = FileManager.default.temporaryDirectory.appending(path: "no-such-\(UUID().uuidString).sh")
        let ok = await withCheckedContinuation { done in
            let started = MacJoin().start(url: missing, line: { _ in }, ended: { ok, _ in done.resume(returning: ok) })
            if !started { done.resume(returning: true) }
        }
        #expect(!ok)
    }
}

/// A token store with nothing in it, that keeps nothing.
struct NoTokens: TokenStore {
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
