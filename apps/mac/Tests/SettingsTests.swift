import AinkradKit
import AinkradUI
import Foundation
import Testing

@testable import AinkradMac

/// Settings' stores and the rules that read them where they apply.
@MainActor
struct SettingsPrefsTests {
    private let scratch = Scratch()
    private var defaults: UserDefaults { scratch.defaults }

    @Test func untouchedSettingsHaveTheMockupsDefaults() {
        #expect(Prefs.keepDraft.read(defaults) && Prefs.showUsage.read(defaults) && Prefs.prDraft.read(defaults))
        #expect(Prefs.offerCleanup.read(defaults))
        #expect(Prefs.staleDays(defaults) == 30)
        #expect(Prefs.branchPrefix(defaults) == nil)
        #expect(
            Prefs.Alert.allCases.filter { $0.isOn(defaults) }
                == [.needsYou, .finished, .failed, .checksFailed, .decisionWaits, .machineOffline, .coreUpdated])
        #expect(PermissionLane.allowList(defaults) == ["read"])
        #expect(SessionPreset.stored(defaults) == SessionPreset(agent: "claude", model: .standard, mode: .manual))
    }

    @Test func storedChoicesAreReadBack() {
        defaults.set("codex", forKey: Prefs.agent.key)
        defaults.set("best", forKey: Prefs.model.key)
        defaults.set("plan", forKey: Prefs.mode.key)
        defaults.set("m1", forKey: Prefs.sessionMachine.key)
        #expect(
            SessionPreset.stored(defaults) == SessionPreset(agent: "codex", model: .best, mode: .plan, machine: "m1"))
        defaults.set("", forKey: Prefs.sessionMachine.key)
        #expect(SessionPreset.stored(defaults).machine == nil)
    }

    @Test func staleDaysStayInRange() {
        defaults.set(0, forKey: Prefs.staleDays.key)
        #expect(Prefs.staleDays(defaults) == 1)
        defaults.set(400, forKey: Prefs.staleDays.key)
        #expect(Prefs.staleDays(defaults) == 90)
        defaults.set(7, forKey: Prefs.staleDays.key)
        #expect(Prefs.staleDays(defaults) == 7)
    }

    @Test func permissionLanesBecomeTheAllowList() {
        defaults.set(true, forKey: PermissionLane.execute.pref.key)
        defaults.set(false, forKey: PermissionLane.read.pref.key)
        #expect(PermissionLane.allowList(defaults) == ["execute"])
        defaults.set(true, forKey: PermissionLane.edit.pref.key)
        defaults.set(true, forKey: PermissionLane.read.pref.key)
        #expect(PermissionLane.allowList(defaults) == ["read", "edit", "execute"])
    }

    @Test func aNewSessionCarriesTheAllowList() {
        defaults.set(true, forKey: PermissionLane.edit.pref.key)
        let body = Operations.CreateSession.Input.Body.JsonPayload(projectId: "p", agent: "claude", prompt: "Hi")
            .withSettings(defaults)
        #expect(body.allow?.map(\.rawValue) == ["read", "edit"])
        #expect(body.branchPrefix == nil)
        defaults.set(" ahmed/ ", forKey: Prefs.branchPrefix.key)
        #expect(
            Operations.CreateSession.Input.Body.JsonPayload(projectId: "p", agent: "claude", prompt: "Hi")
                .withSettings(defaults).branchPrefix == "ahmed/")
    }

    @Test func aPullRequestOpensAsSettingsSay() {
        let body = Operations.OpenSessionPullRequest.Input.Body.JsonPayload(repo: "api").withSettings(defaults)
        #expect(body.draft == true && body.reviewers == nil)
        defaults.set(false, forKey: Prefs.prDraft.key)
        defaults.set("@team, alice", forKey: Prefs.reviewers.key)
        let again = Operations.OpenSessionPullRequest.Input.Body.JsonPayload(repo: "api").withSettings(defaults)
        #expect(again.draft == false && again.reviewers == ["team", "alice"])
    }

    @Test func modelAndModeChoicesFindTheAgentsOwn() {
        let models = [choice("default"), choice("claude-haiku-4"), choice("claude-opus-4")]
        #expect(ModelChoice.standard.pick(in: models) == nil)
        #expect(ModelChoice.fast.pick(in: models) == "claude-haiku-4")
        #expect(ModelChoice.best.pick(in: models) == "claude-opus-4")
        #expect(ModelChoice.best.pick(in: [choice("default")]) == nil)
        let modes = [choice("default"), choice("acceptEdits"), choice("plan")]
        #expect(ModeChoice.manual.pick(in: modes) == nil)
        #expect(ModeChoice.auto.pick(in: modes) == "acceptEdits")
        #expect(ModeChoice.plan.pick(in: modes) == "plan")
        #expect(ModeChoice.plan.pick(in: [choice("default")]) == nil)
    }

    @Test func ownersAreCleanedAndFilterRepos() {
        #expect(OwnerFilter.clean(" @river-dev ") == "river-dev")
        #expect(OwnerFilter.clean("https://github.com/harbor-labs/") == "harbor-labs")
        #expect(OwnerFilter.clean("not an owner") == nil)
        #expect(OwnerFilter.clean("") == nil)
        let repos = ["river-dev/api", "Harbor-Labs/web", "someone/else"]
        #expect(OwnerFilter.filter(repos, owners: [], fullName: { $0 }) == repos)
        #expect(
            OwnerFilter.filter(repos, owners: ["river-dev", "harbor-labs"], fullName: { $0 }) == Array(repos.prefix(2)))
    }

    /// The same cases as Core's `a_branch_prefix_must_start_a_name_git_accepts`.
    @Test func aBranchPrefixCoreWouldRefuseIsNeverSent() {
        for good in ["ahmed/", "ai-", "team/ahmed/", "x.y_z/", ""] {
            #expect(Prefs.prefixProblem(good) == nil, "\(good)")
        }
        for bad in [
            "-x", "/x", "a b/", "a..b", "a//", ".hidden/", "a/.b", "x.lock/", "a~", "a:b", "a@{", "a\\b", "a`b",
            "a$b", "a;b", "a|b", "a'b", "a\"b", "a\u{A0}b", "a\u{200B}b", "a\u{202E}b",
        ] {
            #expect(Prefs.prefixProblem(bad) != nil, "\(bad)")
        }
        #expect(Prefs.prefixProblem(String(repeating: "a", count: 41)) != nil)
        for good in ["main", "release/2.0", "release#1", "feat+x", ""] {
            #expect(Prefs.branchProblem(good) == nil, "\(good)")
        }
        for bad in ["@", "a/", "a.", "x.lock", "main$(id)", "a b", String(repeating: "a", count: 256)] {
            #expect(Prefs.branchProblem(bad) != nil, "\(bad)")
        }
        defaults.set("bad prefix", forKey: Prefs.branchPrefix.key)
        #expect(Prefs.branchPrefix(defaults) == nil)
    }

    @Test func reviewersAreLoginsOrTeams() {
        #expect(Reviewers.parse("@team, alice  org/core") == ["team", "alice", "org/core"])
        #expect(Reviewers.parse("  ").isEmpty)
    }

    @Test func staleAfterFollowsTheSetting() {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        let facts = ProjectFacts(
            repos: [
                RepoFacts(
                    repo: "api", fetchState: .ok, reason: nil, languages: [], commitsThisMonth: 0, weeklyCommits: [],
                    pending: false, lastCommit: nil, openPullRequests: [],
                    branches: [
                        .init(name: "fresh", lastCommitAt: now - 3 * 86_400, inSession: false),
                        .init(name: "older", lastCommitAt: now - 10 * 86_400, inSession: false),
                        .init(name: "oldest", lastCommitAt: now - 40 * 86_400, inSession: false),
                    ])
            ], fetchedAt: now)
        let at = Date(timeIntervalSince1970: 0)
        let project = Project(
            id: "p", name: "P", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at,
            repos: [
                .init(id: "r", name: "api", repoUrl: "https://github.com/o/api", defaultBranch: "main", position: 0)
            ])
        #expect(StaleBranch.all(facts, project: project, now: now, after: 30).map(\.name) == ["oldest"])
        #expect(StaleBranch.all(facts, project: project, now: now, after: 7).map(\.name) == ["oldest", "older"])
    }

    @Test func newProjectPrefersTheSettingsBaseWhenTheRepoHasIt() {
        var draft = NewProjectDraft()
        draft.preferredBase = "develop"
        draft.pickLink("o/api")
        draft.pickLink("o/web")
        draft.keep(.loaded(default: "main", names: ["main", "develop"]), of: "o/api")
        draft.keep(.loaded(default: "main", names: ["main"]), of: "o/web")
        #expect(draft.picks.map(\.branch) == ["develop", "main"])
    }

    @Test func sessionDraftFallsBackToThePreset() {
        let stores = CoreStores()
        let agents = [
            Components.Schemas.AgentInfo(id: "claude", name: "Claude Code", ready: true),
            Components.Schemas.AgentInfo(
                id: "codex", name: "Codex", ready: true, modes: [choice("read-only"), choice("auto")],
                models: [choice("gpt-5"), choice("gpt-5-mini")]),
        ]
        stores.runners.upsert(runner("a", agents: agents))
        stores.runners.upsert(runner("b", agents: agents))
        var draft = SessionDraft()
        #expect(draft.agent(in: stores) == "claude" && draft.runner(in: stores)?.id == "a")
        draft.preset = SessionPreset(agent: "codex", model: .fast, mode: .auto, machine: "b")
        #expect(draft.agent(in: stores) == "codex" && draft.runner(in: stores)?.id == "b")
        #expect(draft.startMode(in: stores) == "auto" && draft.startModel(in: stores) == "gpt-5-mini")
        // A choice made in the composer still wins.
        draft.agent = "claude"
        #expect(draft.agent(in: stores) == "claude")
    }

    @Test func resetLayoutKeepsTheWindows() {
        var strip = Strip()
        strip.open(.sessions)
        strip.open(.projects)
        strip.cycleWidth()
        let fresh = strip.reset()
        #expect(fresh.openApps == strip.openApps && fresh.focused == strip.focused)
        var opened = Strip()
        opened.open(.sessions)
        opened.open(.projects)
        #expect(fresh.columns.map(\.width) == opened.columns.map(\.width))
        #expect(fresh.columns.map(\.width) != strip.columns.map(\.width))
    }

    @Test func resetShortcutsCanBeUndone() {
        let store = ShortcutStore(defaults: defaults)
        let keys = KeyCombo("j")
        store.set(keys, for: .goTo)
        let was = store.changes
        store.resetAll()
        #expect(!store.anyChanged)
        store.restore(was)
        #expect(store.combo(.goTo) == keys)
    }

    private func choice(_ id: String) -> Components.Schemas.Choice { .init(id: id, name: id) }

    private func runner(_ id: String, agents: [Components.Schemas.AgentInfo]) -> Runner {
        Runner(
            id: id, name: id, platform: "linux-x86_64", online: true, agents: agents, version: "0.1.0", lastSeenAt: nil)
    }
}

/// The line under this Mac's name in Settings.
@MainActor
struct ThisMacTests {
    @Test func thisMacSaysTheNameItsMachineGoesBy() {
        #expect(ThisMacModel.line(name: "Studio Mac", machine: "studio").contains("“studio”"))
        #expect(ThisMacModel.line(name: "studio", machine: "studio") == ThisMacModel.line(name: "studio", machine: nil))
    }
}

/// Copy Diagnostics never carries a secret.
struct DiagnosticsTests {
    @Test func redactsTokensAndURLSecrets() {
        let text = Diagnostics.redact(
            "token ak_app_3f9Ks-x and Bearer abc.def at https://me:pw@core.example:7420/api?token=1 ok")
        #expect(!text.contains("ak_app_3f9Ks") && !text.contains("abc.def") && !text.contains("pw@"))
        #expect(!text.contains("token=1") && text.contains("core.example:7420"))
    }

    @Test func listsVersionsAndTheAddress() {
        let text = Diagnostics.text(
            .init(
                app: "0.1.0", build: "12", macOS: "27.2.0", coreName: "river-core", coreVersion: "0.1.0",
                coreAddress: "core.example:7420", link: "Connected"))
        #expect(text.contains("Ainkrad 0.1.0 (build 12)") && text.contains("macOS 27.2.0"))
        #expect(text.contains("Core: river-core (0.1.0)") && text.contains("core.example:7420"))
    }
}

/// Machine alerts: one when a machine goes offline, one when an agent on it logs out.
@MainActor
struct MachineAlertTests {
    @Test func offlineAndLoggedOutAreNoticed() {
        let before: [String: SessionAlerts.RunnerLook] = [
            "a": .init(online: true, ready: ["codex"]), "b": .init(online: true, ready: ["codex"]),
        ]
        let now = [
            runner("a", online: false, ready: true),
            runner("b", online: true, ready: false, error: "Not logged in"),
            runner("new", online: false, ready: true),
        ]
        let all = SessionAlerts.machineAlerts(before: before, now: now, offline: true, loggedOut: true)
        #expect(all.map(\.title) == ["a went offline", "Codex stopped working"])
        #expect(SessionAlerts.machineAlerts(before: before, now: now, offline: false, loggedOut: false).isEmpty)
        // Core gives no login state: any agent going from ready to not ready on an online machine counts, whatever
        // its error says; one that stays ready, or a machine that went offline, doesn't.
        let other = [runner("b", online: true, ready: false, error: "Binary not found")]
        #expect(
            SessionAlerts.machineAlerts(before: before, now: other, offline: true, loggedOut: true).map(\.title)
                == ["Codex stopped working"])
        let still = [runner("b", online: true, ready: true)]
        #expect(SessionAlerts.machineAlerts(before: before, now: still, offline: true, loggedOut: true).isEmpty)
    }

    private func runner(_ id: String, online: Bool, ready: Bool, error: String? = nil) -> Runner {
        Runner(
            id: id, name: id, platform: "linux-x86_64", online: online,
            agents: [.init(id: "codex", name: "Codex", ready: ready, error: error)], version: "0.1.0", lastSeenAt: nil)
    }
}

/// This Mac leaving its Core takes that Core's permission rules with it.
@MainActor
struct SettingsRulesResetTests {
    @Test func aResetForgetsTheRules() async {
        let model = PermissionRulesTests.FakeCore([PermissionRulesTests.rule("r1", "cargo test")]).model()
        await model.load()
        model.reset()
        #expect(model.rules.isEmpty)
    }
}

/// The guard's note rings once: a session already guarded when Ainkrad starts has said nothing new.
@MainActor
struct SessionAlertsGuardTests {
    @Test func aSessionGuardedAtLaunchIsAlreadySeen() {
        let stores = CoreStores()
        var session = Session(
            id: "s1", projectId: "p1", runnerId: "r", agent: "claude", title: "Harbor move", state: .working,
            branch: nil, branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil),
            error: nil, archived: false, createdAt: .now, updatedAt: .now)
        session.workingSince = Date.now.addingTimeInterval(-SessionGuard.long - 60)
        stores.sessions.load([session])
        let scratch = Scratch()
        let alerts = SessionAlerts(
            shell: ShellModel(defaults: scratch.defaults), stores: stores, defaults: scratch.defaults)
        alerts.start()
        #expect(alerts.seenGuarded == ["s1"])
    }
}
