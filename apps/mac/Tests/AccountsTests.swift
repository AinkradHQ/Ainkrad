import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// Agent accounts and GitHub connections: their order, the one in use, and what their pictures say.
@MainActor
struct AccountsTests {
    private let scratch = Scratch()
    private let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func anAccountReadsCoresLogin() {
        let limited = LoginAccount(login("l1", "claude", 2, .limited, until: now + 3 * 3600))
        #expect(limited.label == "l1@river.dev" && limited.priority == 2)
        #expect(limited.state == .limited(until: now + 3 * 3600) && !limited.isReady)
        #expect(LoginAccount(login("l2", "codex", 1, .expired)).state == .expired)
    }

    @Test func theFirstReadyAccountIsInUse() {
        let all = [
            LoginAccount(login("b", "claude", 2, .ready)), LoginAccount(login("a", "claude", 1, .limited)),
            LoginAccount(login("c", "codex", 1, .ready)),
        ]
        let claude = LoginAccount.of("claude", in: all)
        #expect(claude.map(\.id) == ["a", "b"])
        #expect(LoginAccount.inUse(claude)?.id == "b")
        #expect(LoginAccount.inUse([]) == nil)
    }

    @Test func aLimitSaysWhenItEnds() {
        #expect(LoginAccount.back(now + 3 * 3600, now: now) == "back in 3 h")
        #expect(LoginAccount.back(now + 20 * 60, now: now) == "back in 20 min")
        #expect(LoginAccount.back(now - 60, now: now) == nil && LoginAccount.back(nil, now: now) == nil)
    }

    @Test func movingKeepsTheListInRange() {
        #expect(PriorityList.move(["a", "b", "c"], from: 2, to: 0) == ["c", "a", "b"])
        #expect(PriorityList.move(["a", "b", "c"], from: 0, to: 9) == ["b", "c", "a"])
        #expect(PriorityList.move(["a", "b"], from: 1, to: 1) == nil)
        #expect(PriorityList.move(["a"], from: 3, to: 0) == nil)
    }

    @Test func gitHubSaysItsConnectionsAndRepos() {
        let mine = connection("1", "river-dev", .user, 1, repos: 14, owners: ["river-dev", "harbor-labs"])
        let org = connection("2", "harbor-labs", .org, 2, repos: 32, owners: ["Harbor-Labs", "tide"])
        #expect(GitHubConnection.summary([]) == "Not linked")
        #expect(GitHubConnection.summary([mine]) == "@river-dev · 14 repos")
        #expect(GitHubConnection.summary([mine, org]) == "2 connections · 46 repos")
        #expect(org.kindName == "organization")
        let expired = connection("3", "old", .user, 3, state: .expired, repos: 9, owners: [])
        #expect(GitHubConnection.summary([mine, org, expired]) == "3 connections · 46 repos")
        let store = LiveStore(.github)
        store.load([org, mine])
        #expect(store.records.map(\.id) == ["1", "2"])
        #expect(store.owners == ["river-dev", "harbor-labs", "tide"])
    }

    private func connection(
        _ id: String, _ login: String, _ kind: GitHubConnection.KindPayload, _ priority: Int,
        state: GitHubConnection.StatePayload = .ready, repos: Int, owners: [String]
    ) -> GitHubConnection {
        GitHubConnection(
            id: id, login: login, kind: kind, priority: priority, state: state, repos: repos, owners: owners, scopes: []
        )
    }

    @Test func aPinnedAccountIsSentAutoIsNot() {
        let stores = CoreStores()
        stores.runners.upsert(
            Runner(
                id: "m", name: "m", platform: "linux-x86_64", online: true,
                agents: [.init(id: "claude", name: "Claude Code", ready: true)], version: "1", lastSeenAt: nil))
        stores.logins.load([login("a", "claude", 1, .limited), login("b", "claude", 2, .ready)])
        var draft = SessionDraft()
        #expect(draft.loginID(in: stores) == nil && draft.accountTitle(in: stores) == "Auto · b@river.dev")
        draft.preset.pinned = ["claude": "a"]
        #expect(draft.loginID(in: stores) == "a" && draft.accountTitle(in: stores) == "a@river.dev")
        draft.account = ""
        #expect(draft.loginID(in: stores) == nil)
        draft.account = "gone"
        #expect(draft.loginID(in: stores) == nil)
        let body = Operations.CreateSession.Input.Body.JsonPayload(projectId: "p", agent: "claude", prompt: "Hi")
        #expect(body.pinned(to: "a").loginId == "a" && body.pinned(to: nil).loginId == nil)
    }

    @Test func pinnedAccountsAreStoredPerAgent() {
        scratch.defaults.set("lgn_1", forKey: Prefs.account("claude").key)
        scratch.defaults.set("", forKey: Prefs.account("codex").key)
        #expect(SessionPreset.stored(scratch.defaults).pinned == ["claude": "lgn_1"])
    }

    @Test func machinesReadyCountOnlyOnlineOnes() {
        let ready = Components.Schemas.AgentInfo(id: "claude", name: "Claude Code", ready: true)
        let runners = [
            Runner(id: "a", name: "a", platform: "x", online: true, agents: [ready], version: nil, lastSeenAt: nil),
            Runner(id: "b", name: "b", platform: "x", online: false, agents: [ready], version: nil, lastSeenAt: nil),
        ]
        #expect(MachineCount.ready("claude", in: runners) == 1 && MachineCount.ready("codex", in: runners) == 0)
        #expect(Plural.of(1, "machine") == "1 machine" && Plural.of(2, "account") == "2 accounts")
    }

    @Test func theTerminalAndLogUseRealFacts() {
        let runner = Runner(
            id: "a", name: "studio-mac", platform: "x", online: true, agents: [], version: nil, lastSeenAt: now)
        #expect(
            TerminalPreview.answer(core: "river-core", link: "Connected", runners: [runner], sessions: [])
                == ["river-core · connected", "1 machine · 0 working"])
        let lines = LogPreview.lines(runners: [runner], sessions: [])
        #expect(lines.count == 1 && lines[0].text == "studio-mac online")
        #expect(!LogPreview.lines(runners: [], sessions: []).isEmpty)
    }

    private func login(
        _ id: String, _ agent: String, _ priority: Int, _ state: Login.StatePayload, until: Date? = nil
    ) -> Login {
        Login(
            id: id, agent: agent, label: "\(id)@river.dev", priority: priority, state: state, limitedUntil: until,
            kind: .subscription, version: 1, updatedAt: now, updatedBy: "dev")
    }
}
