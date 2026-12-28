import Testing

@testable import AinkradMac

@MainActor
struct LauncherTests {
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
        #expect(Set(groups) == Set(LauncherEntry.Group.allCases))
    }

    @Test func launcherGoesToEveryScreen() {
        let rows = Launcher.rank(Launcher.entries(ShellModel()), query: "")
        let routes = rows.compactMap { row -> Route? in
            if row.entry.group == .goTo, case .route(let r) = row.entry.target { return r }
            return nil
        }
        #expect(routes == Route.allCases)
    }

    @Test func doHoldsTheActions() {
        let shell = ShellModel()
        shell.asks = [ShellItem(id: "a", title: "Run npm install", detail: "Lumen")]
        let titles = Launcher.entries(shell).filter { $0.group == .act }.map(\.title)
        #expect(titles.first == "Allow once: Run npm install")
        let commands = ShellShortcut.allCases.filter { $0.route == nil && $0 != .goTo }.map(\.title)
        #expect(Array(titles.dropFirst()) == commands)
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
