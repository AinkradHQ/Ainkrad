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
            shell: shell, windows: .over(shell, terminals), hosts: hosts, lore: lore, decisions: decisions)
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
}
