import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// The senior review's fixes that are plain logic.
@MainActor
struct ReviewFixTests {
    /// #2: model words are whole tokens: Gemini's "flash" is fast, the "mini" inside "gemini" never counts.
    @Test func fastModelsMatchWholeWordsOnly() {
        let choice = { (id: String) in Components.Schemas.Choice(id: id, name: id) }
        #expect(
            ModelChoice.fast.pick(in: [choice("gemini-2.5-pro"), choice("gemini-2.5-flash")]) == "gemini-2.5-flash")
        #expect(ModelChoice.fast.pick(in: [choice("gemini-2.5-pro")]) == nil)
        #expect(ModelChoice.best.pick(in: [choice("gemini-2.5-flash"), choice("gemini-2.5-pro")]) == "gemini-2.5-pro")
        #expect(ModelChoice.fast.pick(in: [choice("gpt-5"), choice("gpt-5-mini")]) == "gpt-5-mini")
        #expect(ModelChoice.tokens("claude-3.5_haiku/x") == ["claude", "3", "5", "haiku", "x"])
    }

    /// #3: Try Again after a refused API key goes back to the key, cleared; after a browser login, the browser.
    @Test func tryAgainFollowsWhatFailed() async {
        var launches = 0
        let flow = LoginFlow(
            agent: LoginAgent.named("claude"),
            launch: { (_: [String]) async throws(LoginLaunchError) -> any LoginProcess in
                launches += 1
                throw .noBinary
            }, saveKey: { _ in .failed("Core refused it.") }, finished: {})
        flow.useKey()
        flow.key = "sk-wrong"
        await flow.saveTheKey()
        #expect(flow.step == .failed("Core refused it.") && flow.key.isEmpty)
        await flow.tryAgain()
        #expect(flow.step == .key && launches == 0)
        flow.useBrowser()
        await flow.openBrowser()
        #expect(launches == 1)
        await flow.tryAgain()
        #expect(launches == 2)
    }

    /// #17: one rule for ages, short in rows and in a sentence on Logins.
    @Test func agesReadTheSameEverywhere() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        #expect(RelativeAge.short(now - 20, now: now, calendar: calendar) == "now")
        #expect(RelativeAge.ago(now - 20, now: now, calendar: calendar) == "just now")
        #expect(RelativeAge.short(now - 4 * 60, now: now, calendar: calendar) == "4 min")
        #expect(RelativeAge.ago(now - 4 * 60, now: now, calendar: calendar) == "4 min ago")
        #expect(RelativeAge.ago(now - 3 * 3600, now: now, calendar: calendar) == "3 h ago")
        #expect(RelativeAge.ago(now - 20 * 3600, now: now, calendar: calendar) == "Yesterday")
        #expect(RelativeAge.ago(now - 3 * 86_400, now: now, calendar: calendar) == "3 days ago")
        #expect(SessionRow.ago(now - 3 * 86_400, now: now, calendar: calendar) == "3 days")
    }

    /// Session.usageLine: tokens and cost as a row says them, the cost left out on a plan; nothing before any use.
    @Test func usageReadsAsARowSaysIt() {
        func session(_ input: Int, _ output: Int, _ cost: Double?) -> Session {
            Session(
                id: "s", projectId: "p", runnerId: "r", agent: "claude", title: "T", state: .waiting, branch: nil,
                branches: [], mode: nil, pendingAsk: nil, usage: .init(input: input, output: output, costUsd: cost),
                error: nil, archived: false, createdAt: .now, updatedAt: .now)
        }
        #expect(session(0, 0, nil).usageLine(cost: true) == nil)
        #expect(session(400, 20, nil).usageLine(cost: true) == "420 tokens")
        #expect(session(12_000, 400, 0.18).usageLine(cost: true)?.hasPrefix("12.4k tokens · ") == true)
        #expect(session(12_000, 400, 0.18).usageLine(cost: false) == "12.4k tokens")
    }

    /// #11: owners are kept as words, each once, and an earlier list moves over.
    @Test func ownersAreWordsAndMigrate() {
        let scratch = Scratch()
        #expect(OwnerFilter.parse("river-dev, Harbor-Labs harbor-labs") == ["river-dev", "Harbor-Labs"])
        #expect(OwnerFilter.text(["a", "b"]) == "a, b")
        scratch.defaults.set(["river-dev", "tide"], forKey: Prefs.owners.key)
        scratch.defaults.set(false, forKey: "lockUseTouchID")
        Prefs.migrate(scratch.defaults)
        #expect(OwnerFilter.owners(scratch.defaults) == ["river-dev", "tide"])
        #expect(!Prefs.useTouchID.read(scratch.defaults) && scratch.defaults.object(forKey: "lockUseTouchID") == nil)
    }

    /// #15: one account chip title for Settings and the composer.
    @Test func theAccountChipSaysOneThing() {
        let a = LoginAccount(id: "a", agent: "claude", label: "a@x", priority: 1, state: .limited(until: nil))
        let b = LoginAccount(id: "b", agent: "claude", label: "b@x", priority: 2)
        #expect(LoginAccount.chipTitle([], pinned: nil) == "No account yet")
        #expect(LoginAccount.chipTitle([a, b], pinned: nil) == "Auto · b@x")
        #expect(LoginAccount.chipTitle([a], pinned: nil) == "Auto · none ready")
        #expect(LoginAccount.chipTitle([a, b], pinned: "a") == "a@x")
    }

    /// #21: provider keys never reach the log either.
    @Test func providerKeysAreRedacted() {
        let text = AppLog.redact(
            "anthropic sk-ant-api03-AbCdEf123456 openai sk-proj-ZyXw987654321 gh ghp_abcdefgh12345678 app ghs_1_eyJhbGciOiJSUzI1NiJ9.eyJpc3MiOiI0MjQyIn0.bm90LXJlYWw pat github_pat_11ABCDEFG"
        )
        for secret in ["AbCdEf123456", "ZyXw987654321", "abcdefgh12345678", "bm90LXJlYWw", "11ABCDEFG"] {
            #expect(!text.contains(secret))
        }
    }
}
