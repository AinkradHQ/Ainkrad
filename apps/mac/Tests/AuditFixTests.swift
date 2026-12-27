import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// The Settings audit's fixes (Docs/Audits/2026-12-14-settings-e2e-audit.md) that are plain logic.
@MainActor
struct AuditFixTests {
    /// B10: a toast per reason, and when no other account is ready.
    @Test func theSwitchToastSaysWhy() {
        #expect(
            LoginsModel.switchWords(agent: "Claude Code", from: "a@x", to: "b@x", expired: false)
                == "Claude Code switched to b@x — a@x hit its limit.")
        #expect(
            LoginsModel.switchWords(agent: "Claude Code", from: "a@x", to: "b@x", expired: true)
                == "Claude Code switched to b@x — a@x's login expired.")
        #expect(
            LoginsModel.switchWords(agent: "Claude Code", from: "a@x", to: nil, expired: false)
                == "a@x hit its limit. Claude Code has no other ready account.")
        #expect(
            LoginsModel.switchWords(agent: "Claude Code", from: "a@x", to: nil, expired: false, pinned: true)
                == "a@x hit its limit. This AI Session stays on it (pinned).")
        #expect(
            LoginsModel.switchWords(agent: "Codex", from: "a@x", to: nil, expired: true, pinned: true)
                == "a@x's login expired. This AI Session stays on it (pinned).")
    }

    /// B7: starts from Projects and Try Again send the mode, model and pinned account Settings choose.
    @Test func projectStartsUseSettings() {
        let stores = CoreStores()
        let agent = Components.Schemas.AgentInfo(
            id: "claude", name: "Claude Code", ready: true,
            modes: [.init(id: "default", name: "Ask"), .init(id: "plan", name: "Plan")],
            models: [.init(id: "default", name: "Default"), .init(id: "opus", name: "Opus")])
        stores.runners.upsert(
            Runner(id: "m", name: "m", platform: "x", online: true, agents: [agent], version: nil, lastSeenAt: nil))
        stores.logins.load([
            Login(
                id: "lgn_1", agent: "claude", label: "a", priority: 1, state: .ready, kind: .subscription, version: 1,
                updatedAt: .now, updatedBy: "dev")
        ])
        let draft = SessionDraft(
            runner: "m", agent: "claude",
            preset: SessionPreset(agent: "claude", model: .best, mode: .plan, pinned: ["claude": "lgn_1"]))
        let body = Operations.CreateSession.Input.Body.JsonPayload(projectId: "p", agent: "claude", prompt: "Hi")
            .withDefaults(of: draft, in: stores)
        #expect(body.mode == "plan" && body.model == "opus" && body.loginId == "lgn_1")
        let mine = Operations.CreateSession.Input.Body.JsonPayload(
            projectId: "p", agent: "claude", prompt: "Hi", mode: "default"
        ).withDefaults(of: draft, in: stores)
        #expect(mine.mode == "default", "a mode the caller chose is kept")
    }

    /// B21: the app's log is redacted, rotates when large, and gives back its newest lines.
    @Test func theAppLogRotatesAndNeverHoldsATokenNo() async throws {
        let scratch = Scratch()
        let log = AppLog(folder: scratch.folder, maxBytes: 120)
        for i in 0..<6 {
            await log.write("line \(i) with ak_app_SECRET123 and Bearer xyz", at: Date(timeIntervalSince1970: 0))
        }
        let text = try String(contentsOf: scratch.folder.appending(path: "ainkrad.log"), encoding: .utf8)
        #expect(!text.contains("SECRET123") && !text.contains("xyz"))
        #expect(FileManager.default.fileExists(atPath: scratch.folder.appending(path: "ainkrad.1.log").path))
        let newest = await log.newest(1)
        #expect(newest.count == 1 && newest[0].text.hasPrefix("line 5"))
    }

    /// B5: Log In Again names the account it replaces.
    @Test func theCLIIsAskedToLogIn() {
        #expect(CLILoginProcess.arguments(agent: "claude", replacing: nil) == ["login", "claude", "--json"])
        #expect(
            CLILoginProcess.arguments(agent: "claude", replacing: "lgn_1")
                == ["login", "claude", "--json", "--account", "lgn_1"])
    }

    /// G4: Settings list the agent's own models and modes from the machines that report them, online ones first, and a
    /// new session starts on the stored one while the agent still offers it.
    @Test func theAgentsOwnModelsAndModesAreUsed() {
        func runner(_ id: String, online: Bool, models: [String]) -> Runner {
            Runner(
                id: id, name: id, platform: "x", online: online,
                agents: [
                    .init(
                        id: "codex", name: "Codex", ready: true, modes: [.init(id: "auto", name: "Auto")],
                        models: models.map { .init(id: $0, name: $0) })
                ], version: nil, lastSeenAt: nil)
        }
        let runners = [
            runner("off", online: false, models: ["old"]), runner("on", online: true, models: ["gpt-5", "o3"]),
        ]
        let reported = AgentChoices.reported("codex", in: runners)
        #expect(reported.models.map(\.id) == ["gpt-5", "o3"] && reported.modes.map(\.id) == ["auto"])
        #expect(AgentChoices.reported("claude", in: runners).models.isEmpty)

        let stores = CoreStores()
        stores.runners.load(runners)
        var draft = SessionDraft(runner: "on", agent: "codex")
        draft.preset.models = ["codex": "o3"]
        #expect(draft.startModel(in: stores) == "o3")
        draft.preset.models = ["codex": "gone"]
        #expect(draft.startModel(in: stores) == nil)
    }

    /// A machine without a login of its own reports no modes: the mode picked in an earlier session still starts the
    /// next one (they all started in Manual, 2026-12-26 live pass); the machine checks it against the agent.
    @Test func aSavedModeStartsTheNextSessionWhenTheMachineListsNone() {
        let stores = CoreStores()
        stores.runners.load([
            Runner(
                id: "on", name: "box", platform: "linux", online: true,
                agents: [.init(id: "claude", name: "Claude Code", ready: true)], version: nil, lastSeenAt: nil)
        ])
        var draft = SessionDraft(runner: "on", agent: "claude")
        draft.preset.modes = ["claude": "acceptEdits"]
        #expect(draft.startMode(in: stores) == "acceptEdits")
        draft.preset.models = ["claude": "opus"]
        #expect(draft.startModel(in: stores) == "opus")
    }
}
