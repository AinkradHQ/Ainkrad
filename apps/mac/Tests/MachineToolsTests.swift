import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// What a project needs and what a machine has: what is missing, the words, the install line, and where to go instead.
@MainActor
struct MachineToolsTests {
    private let needs = ["go", "node", "docker"]

    private func machine(_ id: String, tools: [String]?) -> Runner {
        Runner(
            id: id, name: id, platform: "linux-x64", online: true,
            agents: [.init(id: "claude", name: "Claude", ready: true)], tools: tools)
    }

    private var session: Session {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        return Session(
            id: "s1", projectId: "p", runnerId: "lab-mini", agent: "claude", title: "Run the Go gates",
            state: .working, branch: "b", branches: [], mode: nil, pendingAsk: nil,
            usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: at,
            updatedAt: at)
    }

    @Test func aMachineLacksTheNeededToolsItDidNotFind() {
        #expect(MachineTools.lacks(needs, tools: ["git", "node"]) == ["go", "docker"])
        #expect(MachineTools.missing(["go", "docker"]) == "No Go and Docker")
        #expect(MachineTools.standing(needs, tools: needs) == "Has Go, Node and Docker")
        #expect(MachineTools.standing(needs, tools: ["node"]) == "No Go and Docker")
        // An older machine doesn't say its tools, and a project may need none: nothing is claimed.
        #expect(MachineTools.lacks(needs, tools: nil).isEmpty)
        #expect(MachineTools.standing(needs, tools: nil) == nil)
        #expect(MachineTools.standing([], tools: ["git"]) == nil)
        #expect(!MachineTools.hasAll(needs, machine("old", tools: nil)))
    }

    @Test func theInstallLineNamesEachSystemsPackages() {
        let tools = ["gh", "go", "pnpm", "cargo", "swift", "docker"]
        #expect(
            MachineTools.installLine(tools, platform: "macos-arm64") == "brew install gh go pnpm rust docker-desktop")
        #expect(
            MachineTools.installLine(tools, platform: "linux-x86_64") == "sudo apt install gh golang cargo docker.io")
        #expect(MachineTools.installLine(["swift", "pnpm"], platform: "linux-x86_64") == nil)
    }

    @Test func aToolIsAddedOrTakenOutInTheListsOrder() {
        #expect(MachineTools.toggled("cargo", in: ["docker", "go"]) == ["go", "cargo", "docker"])
        #expect(MachineTools.toggled("go", in: ["go", "node"]) == ["node"])
    }

    @Test func runAgainNamesAMachineThatHasThemAll() {
        let stores = CoreStores()
        stores.runners.load([
            machine("lab-mini", tools: ["node"]), machine("old-box", tools: nil),
            machine("studio-mac", tools: ["node"]), machine("build-box", tools: needs),
        ])
        let places = RunPlace.all(for: session, in: stores)
        let place = { (needs: [String], sessions: [Session]) in
            SessionToolsNotice.place(
                places, for: session, needs: needs, runners: stores.runners.records, sessions: sessions)
        }
        #expect(place(needs, [])?.title == "Run Again on build-box")
        #expect(place(["swift"], []) == nil)
    }

    @Test func runAgainPrefersACompleteMachineWithAFreeSlot() {
        let stores = CoreStores()
        var full = machine("full-box", tools: needs)
        var free = machine("free-box", tools: needs)
        (full.slots, free.slots) = (1, 1)
        stores.runners.load([full, free])
        var busy = session
        (busy.id, busy.runnerId) = ("s2", "full-box")
        let places = RunPlace.all(for: session, in: stores).sorted { $0.runner > $1.runner }
        let place = { (sessions: [Session], among: [RunPlace]) in
            SessionToolsNotice.place(
                among, for: session, needs: needs, runners: stores.runners.records, sessions: sessions)
        }
        #expect(place([busy], places)?.runner == "free-box")
        // With none free, the first complete one.
        #expect(place([busy], places.filter { $0.runner == "full-box" })?.runner == "full-box")
    }

    @Test(arguments: [(SessionState.working, true), (.waiting, false)])
    func runningAgainStopsOnlyASessionStillAtWork(state: SessionState, stopped: Bool) async throws {
        let core = FakeCore([
            "/sessions": [
                .json(
                    201,
                    #"{"id":"n","project_id":"p","runner_id":"build-box","agent":"claude","title":"Task","state":"starting","branch":null,"mode":null,"usage":{"input":0,"output":0},"archived":false,"created_at":"2027-01-01T00:00:00Z","updated_at":"2027-01-01T00:00:00Z"}"#
                )
            ],
            "/sessions/s1/cancel": [.json(202, "{}")],
        ])
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        let model = SessionsModel(stores: CoreStores(), defaults: Scratch().defaults, remembers: false) { connection }
        var old = session
        (old.state, old.prompt) = (state, "Run the Go gates")
        model.stores.sessions.load([old])
        await model.runAgain("s1", at: RunPlace(runner: "build-box", agent: "claude", title: "", symbol: ""))
        #expect(await core.paths.contains("/sessions/s1/cancel") == stopped)
    }

    @Test func aProjectsRowNamesAnotherCompleteMachineOnlyAsAnExample() {
        let elsewhere = { (runners: [Runner]) in
            MachineNeedsMore.elsewhere(needs, besides: "lab-mini", among: runners)
        }
        let none = "No connected machine has them all, so its AI Sessions can start here."
        #expect(
            elsewhere([machine("build-box", tools: needs)])
                == "Its AI Sessions go to a machine that has everything, like build-box.")
        #expect(elsewhere([machine("studio-mac", tools: ["node"])]) == none)
        #expect(elsewhere([machine("lab-mini", tools: needs), machine("old-box", tools: nil)]) == none)
    }

    @Test func gitIsNeverShownAsANeedAndTheSourceSaysOnlyWhatWasRead() {
        let at = Date(timeIntervalSince1970: 0)
        var project = Project(
            id: "p", name: "Lanterna", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at,
            needs: ["git", "go"])
        #expect(project.toolNeeds == ["go"])
        #expect(ProjectNeedsSections.source(of: project) == "Nothing read from its repos yet")
        project.needsOwn = true
        #expect(ProjectNeedsSections.source(of: project) == "You set these")
    }

    @Test func theInstallLineSaysWhatItLeavesOut() {
        #expect(MachineTools.leftOut(["go", "pnpm"], platform: "linux-x86_64") == "pnpm isn’t in it")
        #expect(MachineTools.leftOut(["pnpm", "swift"], platform: "linux-x86_64") == "pnpm and Swift aren’t in it")
        #expect(MachineTools.leftOut(["go", "pnpm"], platform: "macos-arm64") == nil)
    }

    @Test func aSecondTickStartsFromTheFirstUntilCoreAnsweredBoth() {
        var edit = NeedsEdit()
        edit.sent(["go"])
        edit.sent(["go", "node"])
        edit.answered()
        #expect(edit.list == ["go", "node"])
        edit.answered()
        #expect(edit.list == nil)
    }

    @Test func aMachineOptionSaysWhatItHasOfTheProjectsNeeds() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let stores = CoreStores()
        stores.projects.load([
            Project(
                id: "p", name: "Lanterna", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at,
                needs: needs)
        ])
        stores.sessions.load([session])
        stores.runners.load([machine("build-box", tools: needs), machine("lab-mini", tools: ["node"])])
        let option = { (id: String, has: Int64, slots: Int64) in
            Components.Schemas.DecisionCandidate(
                id: id, label: id,
                scores: [.init(name: "has_tools", value: has), .init(name: "free_slots", value: slots)])
        }
        let full = option("build-box", 1, 1)
        let short = option("lab-mini", 0, 3)
        let decision = CoreDecision(
            id: "d1", at: at, kind: DecisionWords.machine, subject: "s1", level: .suggest, decider: "rules",
            chosen: nil, blocked: nil, candidates: [full, short], pick: "build-box", asked: .suggest, open: true,
            answer: nil, right: nil)
        let model = DecisionsModel(stores: stores) { nil }
        #expect(model.note(full, of: decision) == "Has Go, Node and Docker · 1 free slot")
        #expect(model.note(short, of: decision) == "No Go and Docker · 3 free slots")
        #expect(DecisionWords.note(short, kind: decision.kind) == "missing a needed tool · 3 free slots")
        #expect(DecisionWords.why(decision) == "It isn’t missing a tool the project needs, and another machine is.")
        // The tools changed while the question waits: the line keeps to what Core recorded.
        stores.runners.load([machine("lab-mini", tools: needs)])
        #expect(model.note(short, of: decision) == "missing a needed tool · 3 free slots")
    }
}
