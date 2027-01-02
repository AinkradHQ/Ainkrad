import AinkradKit
import Combine
import Foundation
import Testing

@testable import AinkradMac

/// The menu bar follows the shell: locked greys it out, Lore or Hosts in front changes File's first item. The mirror
/// publishes only when what the menus show changes, so a route change that changes nothing rebuilds nothing.
@MainActor
struct MenuMirrorTests {
    @Test func theMenusFollowTheLockAndTheAppInFront() async {
        let scratch = Scratch()
        let stores = CoreStores()
        let shell = ShellModel(defaults: scratch.defaults)
        let terminals = TerminalsModel(stores: stores, defaults: scratch.defaults) { nil }
        let hosts = HostsModel(stores: stores, source: FakeHostsSource(hosts: []), defaults: scratch.defaults)
        let lore = LoreModel(source: FakeLoreSource(), defaults: scratch.defaults, pending: .memory)
        let decisions = DecisionsModel(stores: stores) { nil }
        let mirror = MenuMirror(
            shell: shell, windows: .over(shell, terminals), hosts: hosts, lore: lore, decisions: decisions,
            projects: ProjectsModel(stores: stores, defaults: scratch.defaults) { nil },
            brain: BrainModel(stores: stores) { nil })
        var published = 0
        let watch = mirror.objectWillChange.sink { published += 1 }
        defer { watch.cancel() }
        #expect(!mirror.state.locked && !mirror.state.lore.inFront)

        shell.locked = true
        #expect(await until { mirror.state.locked }, "locked: greyed out")
        shell.locked = false
        #expect(await until { !mirror.state.locked })

        shell.go(.lore)
        #expect(await until { mirror.state.lore.inFront }, "Lore in front: its titles")
        let before = published
        shell.go(.projects)
        #expect(await until { !mirror.state.lore.inFront })
        #expect(published == before + 1, "one change, one publish")
        shell.go(.machines)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(published == before + 1, "Projects to Machines changes no menu: nothing published")
    }

    /// The session menu's costly part comes at once for another session, and a little later for what changes in it.
    @Test func theSessionMenusDetailFollows() async {
        let scratch = Scratch()
        let stores = CoreStores()
        var session = Session(
            id: "s1", projectId: "p1", runnerId: "m1", agent: "claude", title: "Fix the login", state: .ended,
            branch: nil, branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil),
            error: nil, archived: false, createdAt: .now, updatedAt: .now)
        stores.sessions.upsert(session)
        let shell = ShellModel(defaults: scratch.defaults)
        let terminals = TerminalsModel(stores: stores, defaults: scratch.defaults) { nil }
        let windows = AppWindows.over(shell, terminals)
        let mirror = MenuMirror(
            shell: shell, windows: windows,
            hosts: HostsModel(stores: stores, source: FakeHostsSource(hosts: []), defaults: scratch.defaults),
            lore: LoreModel(source: FakeLoreSource(), defaults: scratch.defaults, pending: .memory),
            decisions: DecisionsModel(stores: stores) { nil },
            projects: ProjectsModel(stores: stores, defaults: scratch.defaults) { nil },
            brain: BrainModel(stores: stores) { nil })
        shell.go(.sessions)
        windows.frontSessions.selection = "s1"
        #expect(await until { mirror.sessionDetail.actions.contains { $0.title == "Archive" } })
        session.archived = true
        stores.sessions.upsert(session)
        #expect(await until { mirror.sessionDetail.actions.contains { $0.title == "Unarchive" } })
    }
}
