import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// Machines' words and rules: state words, slot counts, the map's order, Add Machine's steps and who can be revoked.
@MainActor
struct MachinesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func stateWordsSayOnlineOrWhenLastSeen() {
        #expect(MachineFacts.stateWord(runner("a", online: true)) == "Online")
        #expect(
            MachineFacts.stateWord(runner("a", seen: now.addingTimeInterval(-7200)), now: now)
                == "Offline · last seen 2 h ago")
        #expect(MachineFacts.stateWord(runner("a", seen: nil), now: now) == "Offline · not seen yet")
        #expect(MachineFacts.ago(now.addingTimeInterval(-30), now: now) == "now")
        #expect(MachineFacts.ago(now.addingTimeInterval(-240), now: now) == "4 min ago")
        #expect(MachineFacts.ago(now.addingTimeInterval(-86_400 * 3), now: now) == "3 days ago")
        #expect(MachineFacts.stateWord(.asking) == "Needs you")
        #expect(MachineFacts.stateWord(.waiting) == "Ready")
    }

    @Test func slotsCountRunningSessionsWorkingFirst() {
        let box = runner("box", online: true, slots: 4)
        let sessions = [
            session("1", on: "box", .asking), session("2", on: "box", .working), session("3", on: "box", .waiting),
            session("4", on: "box", .ended), session("5", on: "other", .working),
            session("6", on: "box", .working, archived: true),
        ]
        let slots = MachineFacts.slots(box, sessions: sessions)
        #expect(slots.running.map(\.id) == ["2", "1"])
        #expect(slots.busy == 2)
        #expect(slots.free == 2)
        #expect(slots.ready.map(\.id) == ["3"])
        #expect(slots.lights.map { $0?.id } == ["2", "1", nil, nil])
        #expect(MachineFacts.busyLine(box, slots: slots) == "2 of 4 busy · 1 needs you · 1 to review")
        #expect(MachineFacts.busyLine(box, slots: slots, short: true) == "2 of 4 busy · 1 to review")
    }

    @Test func anOfflineMachineRunsNothingAndUnknownSlotsShowOnlyBusy() {
        let off = runner("off", online: false, slots: 2)
        let slots = MachineFacts.slots(
            off,
            sessions: [
                session("1", on: "off", .interrupted), session("2", on: "off", .waiting),
                session("3", on: "off", .ended),
            ])
        #expect(slots.busy == 0)
        // Every session that isn't over waits for it, whatever its state.
        #expect(MachineFacts.busyLine(off, slots: slots) == "2 AI Sessions wait until it is back")
        #expect(MachineFacts.busyLine(off, slots: MachineFacts.slots(off, sessions: [])) == "Nothing waiting")
        let fresh = runner("new", online: true, slots: nil)
        let busy = MachineFacts.slots(fresh, sessions: [session("1", on: "new", .working)])
        #expect(busy.lights.count == 1)
        #expect(MachineFacts.busyLine(fresh, slots: busy) == "1 busy")
    }

    @Test func theMapListsOnlineMachinesFirstThenByName() {
        let list = [runner("zeta", online: true), runner("alpha"), runner("beta", online: true), runner("Gamma")]
        #expect(MachineFacts.sorted(list).map(\.name) == ["beta", "zeta", "alpha", "Gamma"])
        #expect(MachineFacts.matches(runner("studio", platform: "macos-arm64"), "apple silicon"))
        #expect(!MachineFacts.matches(runner("studio"), "pi"))
    }

    @Test func onlyAskingSessionsNeedYou() {
        let box = runner("box", online: true, slots: 4)
        let idle = (1...6).map { session("\($0)", on: "box", .waiting) }
        #expect(
            MachineFacts.busyLine(box, slots: MachineFacts.slots(box, sessions: idle)) == "0 of 4 busy · 6 to review")
    }

    @Test func anAgentUsesCoresAccountsAndNeverTheMachinesOwn() {
        let claude = Components.Schemas.AgentInfo(id: "claude", name: "Claude Code", ready: true, needsLogin: true)
        let opencode = Components.Schemas.AgentInfo(id: "opencode", name: "OpenCode", ready: true)
        var box = runner("box", online: true)
        box.agents = [claude, opencode]
        // No Claude account in Core: it can't start, so it isn't ready; OpenCode needs none.
        #expect(MachineFacts.needsAccount(claude, accounts: []))
        #expect(MachineFacts.agents(box, accounts: []).map(\.ready) == [false, true])
        #expect(MachineFacts.agents(box, accounts: [])[0].error == "No account in Core")
        #expect(MachineFacts.accountLine(opencode, accounts: []) == "No account needed")

        let a = LoginAccount(id: "a", agent: "claude", label: "a@river.dev", priority: 1, state: .limited(until: nil))
        let b = LoginAccount(id: "b", agent: "claude", label: "b@river.dev", priority: 2)
        #expect(MachineFacts.agents(box, accounts: [a]).map(\.ready) == [false, true])
        #expect(MachineFacts.accountLine(claude, accounts: [a]) == "Core's accounts are all limited")
        #expect(MachineFacts.accountLine(claude, accounts: [b]) == "Uses Core's account")
        #expect(MachineFacts.accountLine(claude, accounts: [b, a]) == "Uses Core's 2 accounts")
    }

    @Test func anAgentWhoseAccountsAreAllLimitedIsNotReady() {
        let claude = Components.Schemas.AgentInfo(id: "claude", name: "Claude Code", ready: true, needsLogin: true)
        var box = runner("box", online: true)
        box.agents = [claude]
        let limited = LoginAccount(id: "a", agent: "claude", label: "a", priority: 1, state: .limited(until: nil))
        let ready = LoginAccount(id: "b", agent: "claude", label: "b", priority: 2)
        let shown = MachineFacts.agents(box, accounts: [limited])
        #expect(shown.map(\.ready) == [false] && shown[0].error == "Core's accounts are all limited")
        #expect(MachineFacts.agents(box, accounts: [limited, ready]).map(\.ready) == [true])
    }

    @Test func aMachinesProjectsComeFromItsSessionsAndSkipArchivedOnes() {
        let stores = CoreStores()
        let at = now
        stores.projects.load(
            ["p1", "p2", "p3"].map {
                Project(id: $0, name: $0, repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at)
            })
        func on(_ id: String, _ project: String, _ runner: String, archived: Bool = false) -> Session {
            var s = session(id, on: runner, .waiting, archived: archived)
            s.projectId = project
            return s
        }
        stores.sessions.load([on("1", "p1", "box"), on("2", "p2", "box", archived: true), on("3", "p3", "other")])
        let model = MachinesModel(stores: stores) { nil }
        #expect(model.projects(on: runner("box")).map(\.id) == ["p1"])
        #expect(model.projects(on: runner("none")).isEmpty)
    }

    @Test func interruptedSessionsWaitWithTheReadyOnes() {
        let box = runner("box", online: true, slots: 2)
        let slots = MachineFacts.slots(box, sessions: [session("1", on: "box", .interrupted)])
        #expect(slots.ready.map(\.id) == ["1"])
    }

    @Test func anAgentsReasonHasNoTrailingFullStop() {
        let agent = Components.Schemas.AgentInfo(
            id: "gemini", name: "Gemini CLI", ready: false, error: "Not logged in.")
        #expect(MachineFacts.reason(agent) == "Not logged in")
    }

    @Test func aChipShowsOnlyTheReasonsFirstSentence() {
        let agent = Components.Schemas.AgentInfo(
            id: "claude", name: "Claude Code", ready: false,
            error: "It didn't answer within 60 s. It said: claude auth status did not answer.")
        #expect(MachineFacts.shortReason(agent) == "It didn't answer within 60 s")
    }

    @Test func theMapSpreadsNodesAroundCoreWithoutOverlap() {
        for width in [700.0, 1052, 1352] {
            for count in 0...8 {
                let layout = MapLayout(width: width, machines: count, devices: 3)
                let spots = layout.machines + [layout.add]
                // Two columns, a fifth and four fifths across, wide enough apart for two machine nodes.
                let xs = Set(spots.map(\.x))
                #expect(xs.count <= 2)
                if let lo = xs.min(), let hi = xs.max(), lo < hi { #expect(hi - lo >= MapSize.machine.width + 32) }
                // No node shares Core's band, and rows are a node's room apart.
                for spot in spots {
                    #expect(abs(spot.y - layout.core.midY) >= MapSize.core.height / 2 + MapLayout.coreGap)
                }
                let ys = Set(spots.map(\.y)).sorted()
                for (a, b) in zip(ys, ys.dropFirst()) { #expect(b - a >= MapLayout.pitch) }
                #expect(layout.devices.allSatisfy { $0.minY > layout.busY })
                // No connector into a lower row of apps runs through an app of the row above.
                for row in layout.connectors.indices.dropFirst() {
                    let x = layout.connectors[row]
                    let above = layout.devices.indices.filter { layout.rowOf[$0] == row - 1 }.map { layout.devices[$0] }
                    #expect(above.allSatisfy { !($0.minX...$0.maxX).contains(x) })
                }
            }
        }
        // Seven apps at 700 pt wrap into even rows; each lower row's connector comes down between apps.
        let many = MapLayout(width: 700, machines: 1, devices: 7)
        #expect(Set(many.rowOf).count > 1)
        for row in many.connectors.indices.dropFirst() {
            let above = many.devices.indices.filter { many.rowOf[$0] == row - 1 }.map { many.devices[$0] }
            #expect(above.allSatisfy { !($0.minX...$0.maxX).contains(many.connectors[row]) })
        }
        // The mockup's four: three machines top-left, top-right, lower-left, Add Machine lower-right.
        let four = MapLayout(width: 1000, machines: 3, devices: 0)
        #expect(four.machines[0].x < four.machines[1].x && four.machines[0].y == four.machines[1].y)
        #expect(four.machines[2].y > four.core.midY && four.add.y == four.machines[2].y)
    }

    @Test func agoWordsAtTheirBoundaries() {
        #expect(MachineFacts.ago(now.addingTimeInterval(-59), now: now) == "now")
        #expect(MachineFacts.ago(now.addingTimeInterval(-60), now: now) == "1 min ago")
        #expect(MachineFacts.ago(now.addingTimeInterval(-3599), now: now) == "59 min ago")
        #expect(MachineFacts.ago(now.addingTimeInterval(-3600), now: now) == "1 h ago")
        #expect(MachineFacts.ago(now.addingTimeInterval(-86_399), now: now) == "23 h ago")
        #expect(MachineFacts.ago(now.addingTimeInterval(-86_400), now: now) == "1 day ago")
        // How long an asking session has waited, as Projects says it.
        #expect(BranchWords.span(now.addingTimeInterval(-30), now: now) == "under a minute")
        #expect(BranchWords.span(now.addingTimeInterval(-22 * 60), now: now) == "22 min")
    }

    @Test func aSystemWithoutArchitectureStaysReadable() {
        #expect(MachineFacts.system("linux").os == "Linux")
        #expect(MachineFacts.system("linux").arch.isEmpty)
        #expect(MachineFacts.platformLine("freebsd-amd64") == "freebsd · amd64")
        #expect(MachineFacts.platformLine("") == "")
    }

    @Test func theCodesMinutesRunOutAtExpiry() {
        var flow = JoinFlow(known: [])
        flow.install = "x"
        flow.expiresAt = now.addingTimeInterval(600)
        #expect(flow.minutesLeft(now: now.addingTimeInterval(600)) == 0)
        #expect(flow.minutesLeft(now: now.addingTimeInterval(900)) == 0)
        #expect(flow.minutesLeft(now: now.addingTimeInterval(599)) == 1)
        #expect(flow.phase(now: now.addingTimeInterval(600)) == .expired)
    }

    @Test func aLineLeavesANodeAtItsEdge() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 40)
        #expect(MapLayout.edge(of: rect, toward: CGPoint(x: 50, y: 200)) == CGPoint(x: 50, y: 40))
        #expect(MapLayout.edge(of: rect, toward: CGPoint(x: 300, y: 20)) == CGPoint(x: 100, y: 20))
        // A target inside the node: the line ends at the target.
        #expect(MapLayout.edge(of: rect, toward: CGPoint(x: 60, y: 25)) == CGPoint(x: 60, y: 25))
    }

    @Test func anElbowTurnsOnceWithARoundedCorner() {
        let path = ElbowLine(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 50)).path(in: .zero)
        #expect(path.currentPoint == CGPoint(x: 100, y: 50))
        #expect(path.boundingRect == CGRect(x: 0, y: 0, width: 100, height: 50))
        // Straight below: one line, no corner.
        let straight = ElbowLine(from: CGPoint(x: 10, y: 0), to: CGPoint(x: 10, y: 30)).path(in: .zero)
        #expect(straight.boundingRect.width == 0)
    }

    @Test func anAppSeenOverAnHourAgoIsOld() {
        var app = device("d", .app)
        app.lastSeenAt = now.addingTimeInterval(-30)
        #expect(!DeviceNode.old(app, now: now))
        app.lastSeenAt = now.addingTimeInterval(-3601)
        #expect(DeviceNode.old(app, now: now))
        app.lastSeenAt = nil
        #expect(DeviceNode.old(app, now: now))
        #expect(DeviceNode.seen(app) == "not seen yet")
    }

    @Test func theKindComesFromThePlatform() {
        #expect(MachineKind(platform: "macos-arm64") == .mac)
        #expect(MachineKind(platform: "linux-aarch64") == .board)
        #expect(MachineKind(platform: "linux-x86_64") == .server)
        #expect(MachineKind(platform: "linux-aarch64", memoryMb: 24 * 1024) == .server)
        #expect(MachineFacts.platformLine("macos-arm64") == "macOS · Apple silicon")
    }

    @Test func aMachineSaysWhatItCarriesAndWhenGhIsMissing() {
        func runner(_ platform: String, memoryMb: Int? = nil, tools: [String]? = nil) -> Runner {
            Runner(
                id: "m", name: "lab", platform: platform, online: true, agents: [], memoryMb: memoryMb, tools: tools)
        }
        #expect(MachineFacts.comfortable(runner("macos-arm64", memoryMb: 16 * 1024)) == 4)
        #expect(MachineFacts.comfortable(runner("linux-x64", memoryMb: 1024)) == 1)
        #expect(MachineFacts.comfortable(runner("linux-x64")) == nil)
        #expect(MachineFacts.lacksGh(runner("linux-x64", tools: ["git"])))
        #expect(!MachineFacts.lacksGh(runner("linux-x64", tools: ["git", "gh"])))
        // An older machine doesn't say its tools: nothing is claimed.
        #expect(!MachineFacts.lacksGh(runner("linux-x64")))
        #expect(MachineFacts.installGh("macos-arm64") == "brew install gh")
        #expect(MachineFacts.installGh("linux-arm64") == "sudo apt install gh")
    }

    @Test func addMachineMakesACodeWaitsThenJoinsOrExpires() {
        var flow = JoinFlow(known: ["old"])
        #expect(flow.phase(now: now) == .making)
        flow.install = "curl -fsSL https://core.example/j/ABCD-1234 | sh"
        flow.expiresAt = now.addingTimeInterval(600)
        #expect(flow.phase(now: now) == .ready)
        #expect(flow.minutesLeft(now: now.addingTimeInterval(61)) == 9)
        flow.copied = true
        #expect(flow.phase(now: now) == .waiting)
        // Machines not loaded yet: the first look learns them and joins nothing.
        var early = JoinFlow(known: nil)
        early.install = "x"
        let notLoaded = early.notice([runner("old")], loaded: false)
        let learned = early.notice([runner("old")])
        let found = early.notice([runner("old"), runner("new")])
        #expect(!notLoaded && !learned && found)
        flow.notice([runner("old")])
        #expect(flow.phase(now: now) == .waiting)
        #expect(flow.phase(now: now.addingTimeInterval(600)) == .expired)
        // Joined just after the code ran out: it was claimed in time.
        flow.notice([runner("old"), runner("new")])
        #expect(flow.phase(now: now.addingTimeInterval(700)) == .joined("new"))
        var again = JoinFlow(known: [])
        #expect(again.id != flow.id)
        again.failure = "Core is unreachable"
        #expect(again.phase(now: now) == .failed("Core is unreachable"))
        again.reset()
        #expect(again.phase(now: now) == .making)
    }

    @Test func thisDeviceAndMachinesCantBeRevokedFromTheList() {
        let mine = device("d1", .app)
        #expect(!MachineFacts.canRevoke(mine, me: "d1"))
        #expect(MachineFacts.canRevoke(device("d2", .app), me: "d1"))
        #expect(!MachineFacts.canRevoke(device("m1", .runner), me: "d1"))
        // Before `/me` answers, any app could be this Mac.
        #expect(!MachineFacts.canRevoke(device("d2", .app), me: nil))
    }

    @Test func addMachineAnswersEachRequestOnce() {
        let model = MachinesModel(stores: CoreStores()) { nil }
        model.answerAddMachine(0)
        #expect(model.join == nil)
        model.answerAddMachine(1)
        #expect(model.join != nil)
        model.join = nil
        model.answerAddMachine(1)
        #expect(model.join == nil)
    }

    // MARK: Helpers

    private func runner(
        _ name: String, online: Bool = false, platform: String = "linux-x86_64", seen: Date? = nil, slots: Int? = nil
    ) -> Runner {
        Runner(
            id: name, name: name, platform: platform, online: online, agents: [], version: "0.1.0", lastSeenAt: seen,
            slots: slots)
    }

    private func session(_ id: String, on runner: String, _ state: SessionState, archived: Bool = false) -> Session {
        Session(
            id: id, projectId: "p", runnerId: runner, agent: "claude", title: "Task \(id)", state: state, branch: "b",
            branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil,
            archived: archived, createdAt: now, updatedAt: now)
    }

    private func device(_ id: String, _ kind: Components.Schemas.DeviceKind) -> Device {
        Device(id: id, name: id, kind: kind, platform: "macos-arm64", createdAt: now)
    }
}
