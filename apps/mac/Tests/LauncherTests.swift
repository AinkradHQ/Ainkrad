import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

@MainActor
struct LauncherTests: BrainFixtures {
    private func entries(_ titles: [String]) -> [LauncherEntry] {
        titles.map { LauncherEntry(id: $0, title: $0, symbol: "square", group: .goTo, target: .route(.home)) }
    }

    // Cases ported from the old app's ShellTests.
    @Test func initialsAndScatteredLettersFind() {
        let all = entries(["Terminals", "New agent session", "Citadel Board", "Settings"])
        #expect(Launcher.rank(all, query: "trm").first?.entry.id == "Terminals")
        #expect(Launcher.rank(all, query: "ns").first?.entry.id == "New agent session")
        #expect(Launcher.rank(all, query: "cit bo").first?.entry.id == "Citadel Board")
        #expect(Launcher.rank(all, query: "zzz").isEmpty)
    }

    @Test func emptyQueryKeepsGroupOrder() {
        let shell = ShellModel()
        shell.projects = [ShellItem(id: "p", title: "Harbor", detail: "example/harbor")]
        shell.running = [ShellItem(id: "s", title: "Fix the login", detail: "Harbor · claude")]
        shell.hosts = [ShellItem(id: "h", title: "db-primary", detail: "ubuntu@10.0.4.12")]
        let groups = Launcher.rank(Launcher.entries(shell), query: "").map(\.entry.group)
        #expect(groups == groups.sorted())
        // Terminals and memories are only found by name, once something is typed.
        #expect(Set(groups) == Set(LauncherEntry.Group.allCases).subtracting([.terminals, .brain]))
    }

    @Test func launcherGoesToEveryScreen() {
        let rows = Launcher.rank(Launcher.entries(ShellModel()), query: "")
        let routes = rows.compactMap { row -> Route? in
            if row.entry.group == .goTo, case .route(let r) = row.entry.target { return r }
            return nil
        }
        #expect(routes == Route.allCases)
    }

    @Test func aLongMemoryIsNotFoundByInitialsOrScatteredLetters() {
        let stores = CoreStores()
        stores.memories.upsert(
            memory(
                "m1", .rule,
                "Prefer our release train over hotfixes. A fix waits for the next cut unless the build is broken for "
                    + "everyone, and then it goes out with a note that says what broke and who was told."))
        stores.sessions.upsert(
            Session(
                id: "s1", projectId: "p1", runnerId: "m1", agent: "claude", title: "Control-plane test DB port",
                state: .ended, branch: nil, branches: [], mode: nil, pendingAsk: nil,
                usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: now,
                updatedAt: now))
        let rows = Launcher.rank(Launcher.entries(ShellModel(), stores: stores, query: "port"), query: "port")
        #expect(rows.first { $0.id != "lore.search" }?.entry.target == .action(.openSession(id: "s1")))
        #expect(!rows.contains { $0.entry.target == .memory("m1", project: nil) })
    }

    @Test func scatteredLettersShowOnlyWhenNothingElseFits() {
        let all = entries(["Port forwarding", "Pick our tests"])
        #expect(Launcher.rank(all, query: "port").map(\.id) == ["Port forwarding"])
        #expect(Launcher.rank(all, query: "pkt").map(\.id) == ["Pick our tests"])
        let real = Launcher.rank(Launcher.entries(ShellModel(), query: "trm"), query: "trm")
        #expect(real.contains { $0.entry.target == .route(.terminals) }, "the note search row isn't a fit")
    }

    @Test func typingFindsFinishedSessionsNotesMemoriesTerminalsAndReposByName() {
        let stores = CoreStores()
        stores.sessions.upsert(
            Session(
                id: "s1", projectId: "p1", runnerId: "m1", agent: "claude", title: "Harbor monorepo move",
                state: .ended, branch: nil, branches: [], mode: nil, pendingAsk: nil,
                usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: now,
                updatedAt: now))
        stores.notes.upsert(
            NoteSummary(
                id: "n1", folderId: nil, title: "Harbor monorepo: decisions", preview: "", pinned: false, version: 1,
                wordCount: 2, linkedCount: 0, updatedBy: nil, createdAt: now, updatedAt: now))
        stores.memories.upsert(memory("m1", .rule, "Harbor builds run in the container."))
        stores.terminals.upsert(terminal("harbor shell", age: 10))
        stores.projects.upsert(
            Project(
                id: "p1", name: "Orbit", repoUrl: "https://github.com/example/harbor-web.git", defaultBranch: "main",
                createdAt: now, updatedAt: now))
        let found = { (query: String) in
            Launcher.rank(Launcher.entries(ShellModel(), stores: stores, query: query), query: query)
                .map(\.entry.target)
        }
        let all = found("harbor")
        #expect(all.contains(.action(.openSession(id: "s1"))))
        // Its state and age, so two AI Sessions with one name can be told apart.
        let later = now.addingTimeInterval(3 * 3600)
        let row = Launcher.entries(ShellModel(), stores: stores, query: "harbor", now: later)
            .first { $0.target == .action(.openSession(id: "s1")) }
        #expect(row?.trailing == "Done · 3 h")
        #expect(all.contains(.action(.lore(.open("n1")))))
        #expect(all.contains(.memory("m1", project: nil)))
        #expect(all.contains(.terminal("harbor shell")))
        #expect(all.contains(.project("p1")))
        #expect(found("monorepo decisions").contains(.action(.lore(.open("n1")))))
    }

    @Test func bestHitLeadsAndItsGroupComesFirst() {
        let shell = ShellModel()
        shell.projects = [ShellItem(id: "p", title: "Machinery", detail: "example/machinery")]
        let rows = Launcher.rank(Launcher.entries(shell), query: "machines")
        #expect(rows.first?.entry.target == .route(.machines))
        let new = Launcher.rank(Launcher.entries(shell), query: "new ai")
        #expect(new.first?.entry.title == "New AI Session")
    }

    @Test func keywordsFindWithLessWeight() {
        let rows = Launcher.rank(Launcher.entries(ShellModel()), query: "runner")
        #expect(rows.first?.entry.target == .command(.addMachine))
    }
}
